defmodule WardrikDaemon.Operations do
  @moduledoc """
  The daemon's own operations, as `priv/openapi.json` describes them, run for a caller. Its HTTP
  routes and its MCP tools both run them.

      operations = WardrikDaemon.Operations.new(daemon, scope)
      {:ok, %{"tokens" => _tokens}} = WardrikDaemon.Operations.run(operations, "tokens.list", %{})

  Each takes one input: its path and query parameters and its body, together. It's checked
  against the operation's schema, then the caller is checked. Each route's description says what
  the caller needs.
  """

  alias Wardrik.Error
  alias WardrikDaemon.AgentRecords
  alias WardrikDaemon.Allowed
  alias WardrikDaemon.Ceiling
  alias WardrikDaemon.ConfigEditor
  alias WardrikDaemon.Connections
  alias WardrikDaemon.CreateAgent
  alias WardrikDaemon.Docs
  alias WardrikDaemon.Health
  alias WardrikDaemon.OwnedAPIs
  alias WardrikDaemon.OwnedChannels
  alias WardrikDaemon.OwnedComputers
  alias WardrikDaemon.Owners
  alias WardrikDaemon.Packs
  alias WardrikDaemon.Password
  alias WardrikDaemon.PersonalData
  alias WardrikDaemon.PersonalData.Erasure
  alias WardrikDaemon.Tokens

  @enforce_keys [:daemon, :scope]
  defstruct @enforce_keys

  @typedoc "The daemon, as `WardrikDaemon.HTTP` holds it, and the scope its caller acts in."
  @type t() :: %__MODULE__{daemon: map(), scope: Wardrik.Scope.t()}

  @typedoc """
  An operation: its `:id`, `:summary`, `:description`, `:effect`, HTTP `:method`, `:path`,
  `:parameters`, success `:status`, whether it takes a `:body` (`:required`, `:optional` or
  `:none`), and one `:input` schema for its parameters and body. The input's `"examples"` are the
  request body's named examples, each with its name as `"name"`.
  """
  @type operation() :: %{
          id: String.t(),
          summary: String.t(),
          description: String.t(),
          effect: String.t(),
          method: String.t(),
          path: String.t(),
          parameters: [%{name: String.t(), in: String.t()}],
          status: pos_integer(),
          body: :required | :optional | :none,
          input: map()
        }

  @openapi_path Application.app_dir(:wardrik_daemon, "priv/openapi.json")
  @external_resource @openapi_path
  @openapi @openapi_path
           |> File.read!()
           |> JSON.decode!()

  # A definition goes beside an agent's name, so its keys are the agent's input too.
  @definition "agent.define"
              |> WardrikProtocol.operation()
              |> get_in([:input, "properties"])
              |> Map.delete("agent")

  local = fn local, document, value ->
    case value do
      %{"$ref" => "#/" <> pointer} ->
        local.(local, document, get_in(document, String.split(pointer, "/")))

      %{} = map ->
        Map.new(map, fn {key, value} -> {key, local.(local, document, value)} end)

      list when is_list(list) ->
        Enum.map(list, &local.(local, document, &1))

      value ->
        value
    end
  end

  @operations (for {path, methods} <- @openapi["paths"],
                   {method, operation} <- methods,
                   into: %{} do
                 operation = local.(local, @openapi, operation)
                 parameters = operation["parameters"] || []

                 content =
                   get_in(operation, ["requestBody", "content", "application/json"]) || %{}

                 body = content["schema"]

                 examples =
                   for {name, %{"value" => value}} <- Map.get(content, "examples", %{}),
                       do: Map.put(value, "name", name)

                 input =
                   Enum.reduce(
                     parameters,
                     body || %{"type" => "object", "additionalProperties" => false},
                     fn parameter, input ->
                       schema =
                         Map.put_new(parameter["schema"], "description", parameter["description"])

                       input
                       |> Map.update(
                         "properties",
                         %{parameter["name"] => schema},
                         &Map.put(&1, parameter["name"], schema)
                       )
                       |> then(fn input ->
                         if parameter["required"],
                           do:
                             Map.update(
                               input,
                               "required",
                               [parameter["name"]],
                               &[parameter["name"] | &1]
                             ),
                           else: input
                       end)
                     end
                   )

                 input =
                   if operation["operationId"] == "agents.create",
                     do:
                       input
                       |> Map.update!("properties", &Map.merge(@definition, &1))
                       |> Map.put("additionalProperties", false),
                     else: input

                 input =
                   if examples == [],
                     do: input,
                     else: Map.put(input, "examples", examples)

                 {status, _response} =
                   Enum.find(operation["responses"], fn {status, _response} -> status < "300" end)

                 {operation["operationId"],
                  %{
                    id: operation["operationId"],
                    summary: operation["summary"],
                    description: operation["description"],
                    effect: operation["x-wardrik-effect"],
                    method: method,
                    path: path,
                    parameters: Enum.map(parameters, &%{name: &1["name"], in: &1["in"]}),
                    status: String.to_integer(status),
                    body:
                      cond do
                        body == nil -> :none
                        operation["requestBody"]["required"] -> :required
                        true -> :optional
                      end,
                    input: input
                  }}
               end)

  @inputs Map.new(@operations, fn {id, operation} -> {id, JSV.build!(operation.input)} end)

  @saved %{"computers" => OwnedComputers, "apis" => OwnedAPIs, "channels" => OwnedChannels}
  @verbs %{"list" => "read", "put" => "put", "remove" => "delete"}
  @saved_operations for {kind, module} <- @saved,
                        {verb, permission} <- @verbs,
                        into: %{},
                        do: {"#{kind}.#{verb}", {module, verb, permission}}
  @saved_operations Map.put(
                      @saved_operations,
                      "computers.prepare",
                      {OwnedComputers, "prepare", "put"}
                    )
  @deployment ~w(config.read config.save health.check password.set)
  @personal ~w(person.export person.erase)

  @doc "Returns the daemon's operations for `daemon`, run in `scope`."
  @spec new(map(), Wardrik.Scope.t()) :: t()
  def new(daemon, scope), do: %__MODULE__{daemon: daemon, scope: scope}

  @doc "Returns every operation."
  @spec list() :: [operation()]
  def list, do: Map.values(@operations)

  @doc "Returns the operation `id`, or `nil`."
  @spec get(String.t()) :: operation() | nil
  def get(id), do: Map.get(@operations, id)

  @doc """
  Returns a `Wardrik.HTTP.MCP.Tool` for each operation, except `person.export` and `person.erase`:
  a model never reaches a person's data as a whole.
  """
  @spec build_tools(t()) :: [Wardrik.HTTP.MCP.Tool.t()]
  def build_tools(%__MODULE__{} = operations) do
    for {id, operation} <- @operations,
        id not in @personal,
        do: Wardrik.HTTP.MCP.Tool.new(operation, &run(operations, id, &1))
  end

  @doc """
  Runs the operation `id` with `input`. Returns its output, `nil` for none.

  `id` is one of the daemon's operations or one of Wardrik's, such as `policies.put`.
  `Wardrik.run/3` runs Wardrik's operations, in the same scope.
  """
  @spec run(t(), String.t(), map()) :: {:ok, term()} | {:error, Error.t()}
  def run(%__MODULE__{} = operations, id, input) when is_map_key(@operations, id) do
    with {:ok, input} <- validate_input(id, input),
         do: perform(operations, id, Wardrik.name_owner(operations.scope, input))
  end

  def run(%__MODULE__{scope: scope}, id, input), do: Wardrik.run(scope, id, input)

  defp validate_input(id, input) do
    case JSV.validate(input, Map.fetch!(@inputs, id)) do
      {:ok, input} -> {:ok, input}
      {:error, error} -> {:error, Error.new(:invalid_request, Exception.message(error))}
    end
  end

  # Each agent is listed only where the caller may read it, so they learn of no other.
  defp perform(%{daemon: daemon, scope: scope}, "agents.find", %{"owner" => owner} = input) do
    with :ok <- Allowed.check_owner_name(owner),
         :ok <- Allowed.check_kept(owner, daemon.orgs) do
      records =
        for record <- AgentRecords.in_org(daemon.store, Owners.org(owner)),
            input["name"] in [nil, record.name],
            do: record

      with {:ok, listed} <- list_readable(scope, records) do
        {:ok, %{"agents" => encode_records(daemon, listed)}}
      end
    end
  end

  defp perform(%{daemon: daemon, scope: scope}, "agents.create", %{"owner" => owner} = input) do
    with :ok <- Allowed.check_owned(daemon, scope, owner, {"agent.create", :agents}),
         {:ok, record} <- CreateAgent.create(daemon, scope, {owner, Map.delete(input, "owner")}) do
      [agent] = encode_records(daemon, [record])
      {:ok, agent}
    end
  end

  defp perform(operations, "packs.preview", input), do: Packs.preview(operations, input)
  defp perform(operations, "packs.install", input), do: Packs.install(operations, input)

  defp perform(%{daemon: daemon, scope: scope}, "ceilings.list", %{"owner" => owner}) do
    with :ok <- Allowed.check_owned(daemon, scope, owner, {"ceiling.read", :ceiling}),
         {:ok, ceilings} <- Ceiling.list(daemon, owner),
         do: {:ok, %{"ceilings" => ceilings}}
  end

  defp perform(operations, id, input) when is_map_key(@saved_operations, id) do
    saved = Map.fetch!(@saved_operations, id)
    perform_saved(operations, saved, input)
  end

  # A caller's connections are their own, as the principal their token acts as.
  defp perform(%{daemon: daemon, scope: scope}, "connections.pair", input) do
    %{"provider" => provider, "code" => code} = input

    with :ok <-
           Allowed.check_authorized(
             scope,
             "connection.connect",
             {:connection, scope.principal.id}
           ),
         do: Connections.pair(daemon, scope.principal, {provider, code})
  end

  defp perform(operations, id, input) when id in @personal,
    do: perform_personal(operations, id, input)

  defp perform(operations, id, input) when id in @deployment,
    do: perform_deployment(operations, id, input)

  defp perform(%{daemon: daemon}, "docs.search", %{"query" => query}),
    do: Docs.search(daemon.docs, query)

  defp perform(%{daemon: daemon}, "docs.read", %{"url" => url}), do: Docs.read(daemon.docs, url)

  defp perform(%{daemon: daemon, scope: scope}, "tokens.list", _input) do
    with :ok <- Allowed.check_authorized(scope, "token.read", {:token, "*"}) do
      tokens =
        daemon.store
        |> Tokens.list()
        |> Enum.map(&Tokens.json/1)

      {:ok, %{"tokens" => tokens}}
    end
  end

  # The subject is checked as the resource, so a rule's names can say whom a token may act as.
  defp perform(%{daemon: daemon, scope: scope}, "tokens.create", input) do
    with :ok <- Allowed.check_authorized(scope, "token.create", {:token, input["subject"]}),
         do: Tokens.issue(daemon.store, input)
  end

  defp perform(%{daemon: daemon, scope: scope}, "tokens.revoke", %{"id" => id}) do
    with :ok <- Allowed.check_authorized(scope, "token.delete", {:token, id}),
         :ok <- Tokens.revoke(daemon.store, id),
         do: {:ok, nil}
  end

  defp perform(%{daemon: daemon, scope: scope}, "tokens.web", input) do
    with {:ok, url} <- WardrikDaemon.Web.sign_in(daemon, scope, agent: input["agent"]),
         do: {:ok, %{"url" => url}}
  end

  defp perform_personal(%{daemon: daemon, scope: scope}, id, %{"owner" => owner}) do
    with :ok <- PersonalData.check_person(owner),
         :ok <- Allowed.check_owned(daemon, scope, owner, {id, :person}),
         do: run_personal(daemon, id, owner, scope)
  end

  defp run_personal(daemon, "person.export", owner, scope),
    do: PersonalData.export(daemon, owner, by: scope)

  defp run_personal(daemon, "person.erase", owner, scope) do
    with {:ok, erasure} <- PersonalData.erase(daemon, owner, by: scope),
         do: {:ok, Erasure.json(erasure)}
  end

  defp perform_saved(
         %{daemon: daemon, scope: scope} = operations,
         {module, verb, permission},
         %{"owner" => owner} = input
       ) do
    {_use, resource} = module.use()
    action = "#{resource}.#{permission}"

    with :ok <- Allowed.check_owned(daemon, scope, owner, {action, resource}),
         do: run_saved(operations, {module, verb}, input)
  end

  defp run_saved(operations, {module, "list"}, %{"owner" => owner}),
    do: module.list(operations, owner)

  defp run_saved(operations, {module, "put"}, input), do: module.put(operations, input)
  defp run_saved(operations, {module, "remove"}, input), do: module.remove(operations, input)
  defp run_saved(operations, {module, "prepare"}, input), do: module.prepare(operations, input)

  defp perform_deployment(%{daemon: daemon, scope: scope}, "config.read", _input) do
    with :ok <- Allowed.check_authorized(scope, "config.read", {:deployment, "config"}),
         do: ConfigEditor.read(daemon.editor, config_schema())
  end

  defp perform_deployment(%{daemon: daemon, scope: scope}, "config.save", settings) do
    with :ok <- Allowed.check_authorized(scope, "config.save", {:deployment, "config"}),
         do: ConfigEditor.save(daemon.editor, scope, settings: settings, schema: config_schema())
  end

  defp perform_deployment(%{daemon: daemon, scope: scope}, "health.check", _input) do
    with :ok <- Allowed.check_authorized(scope, "config.read", {:deployment, "config"}),
         do: {:ok, Health.check(daemon.health, scope)}
  end

  defp perform_deployment(%{daemon: daemon, scope: scope}, "password.set", %{
         "password" => password
       }) do
    with :ok <- Allowed.check_authorized(scope, "token.create", {:token, "user:admin"}),
         :ok <- set_password(daemon.store, password),
         do: {:ok, nil}
  end

  defp set_password(store, password) do
    with {:error, why} <- Password.set(store, password),
         do: {:error, Error.new(:invalid_request, why)}
  end

  defp config_schema, do: Map.fetch!(@operations, "config.save").input

  defp list_readable(scope, records) do
    ids = Enum.map(records, & &1.id)

    with {:ok, %{"agents" => agents}} <- Wardrik.run(scope, "agents.list", %{"agents" => ids}) do
      listed = MapSet.new(agents, & &1["id"])
      {:ok, Enum.filter(records, &(&1.id in listed))}
    end
  end

  defp encode_records(%{wardrik: wardrik}, records) do
    names = WardrikDaemon.Agents.read_display_names(wardrik, records)

    for record <- records do
      %{
        "id" => record.id,
        "name" => record.name,
        "display_name" => Map.fetch!(names, record.id),
        "org" => record.org,
        "owner" => record.owner
      }
    end
  end
end
