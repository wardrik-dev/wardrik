defmodule WardrikDaemon.CreateAgent do
  @moduledoc """
  Makes an agent by name: mints its ID, records it, and defines it.

  `POST /v1/owners/{owner}/agents` uses it, and so do two tools:

      tools: [self/*, agents/*, agent_create, org_agent_create]

    * `agent_create` makes a worker for the calling agent's owner. A person's own agent makes the
      person's agents: they're private to the person, and work for them, also on a schedule.
    * `org_agent_create` makes a worker for the calling agent's org. It works for no one, so on a
      schedule it uses only what the org shares. An agent uses it only when a person asks for one.
    * Either worker gets the calling agent's org and policy, and waits on a person
      unless the policy allows it.
    * Either is checked as `create` on `agent` for the new agent's owner. When the calling agent
      works for a person, `org_agent_create` is also checked as that person, so a person's own
      assistant makes the org's agents only for a person who may.

  An agent made `from` another of its org gets that agent's definition, without its triggers and
  notify targets, which stay the original's. The fields given beside `from` replace the copied ones.
  A reload that defines the original again defines its copies again, and each copy keeps its own
  triggers and notify targets. See `WardrikDaemon.Direct.Members`.
  """

  @behaviour Wardrik.Capability

  alias Wardrik.Error
  alias WardrikDaemon.AgentRecords
  alias WardrikDaemon.Agents
  alias WardrikDaemon.Owners

  @openapi_path Application.app_dir(:wardrik_daemon, "priv/openapi.json")
  @external_resource @openapi_path
  @input @openapi_path
         |> File.read!()
         |> JSON.decode!()
         |> get_in(["components", "schemas", "agent_input"])
         |> JSV.build!()

  @kept_back ["triggers", "notify"]

  @typedoc "What it needs: the Wardrik's `:wardrik` name, and the daemon's own `:store`."
  @type daemon() :: %{required(:wardrik) => atom(), required(:store) => Wardrik.Store.t()}

  @doc """
  Makes the agent `input` describes for `owner`: its `name`, its definition, and the ID of the agent
  it's made `from`, if any. The caller checks access. `scope` reads the original and defines the
  new agent.
  """
  @spec create(daemon(), Wardrik.Scope.t(), {String.t(), map()}) ::
          {:ok, AgentRecords.t()} | {:error, Error.t()}
  def create(daemon, scope, {owner, input}) do
    with :ok <- an_owner_of_agents(owner),
         {:ok, %{"name" => name} = input} <- valid(input),
         {:ok, definition} <- inherit(daemon, scope, owner, input),
         {:ok, record} <- create_record(daemon, {owner, name}, input["from"]),
         {:ok, _snapshot} <- define(daemon, scope, record, definition) do
      released = AgentRecords.release(daemon.store, record)
      {:ok, released}
    end
  end

  @doc "Returns `definition` without its triggers and notify targets, for a copy."
  @spec copy(map()) :: map()
  def copy(definition), do: Map.drop(definition, @kept_back)

  @doc "Returns `definition` for a copy that is defined as `own` now, which keeps its triggers and notify targets."
  @spec copy_over(map(), map()) :: map()
  def copy_over(definition, own) do
    definition
    |> copy()
    |> Map.merge(Map.take(own, @kept_back))
  end

  @impl Wardrik.Capability
  def tools(%Wardrik.Context{agent_id: id, principal: principal}, opts) do
    {whose, opts} = Keyword.pop(opts, :for, :own)
    daemon = Map.new(opts)
    run = fn args, _context -> make(daemon, {id, principal}, whose, args) end

    [
      Wardrik.Tool.new!(
        name: name(whose),
        description: describe(whose),
        schema: [
          name: [
            type: :string,
            required: true,
            doc: "Its name, unique in your org: lowercase words joined by dashes"
          ],
          definition: [
            type: :map,
            required: true,
            doc:
              "The definition: model, instructions, tools, triggers and the other fields. In its workspace.shared, write each agent of your org as agent:NAME."
          ]
        ],
        run: run,
        annotations: [gated: true]
      )
    ]
  end

  defp name(:own), do: "agent_create"
  defp name(:org), do: "org_agent_create"

  defp describe(:own),
    do:
      "Make a worker for whoever you work for, with a name of its own, and give it a definition: its description, instructions, tools and triggers. A person's worker is theirs: only they reach it, and it works for them, also on a schedule, with their own accounts. It's held to your policy. Answers its ID."

  defp describe(:org),
    do:
      "Make a worker for your whole org, with a name of its own, and define it. It works for no one, so on a schedule it uses only what the org shares, and everyone in the org may reach it. Use it only when a person asks for an agent for their team or org. Answers its ID."

  defp make(_daemon, {id, nil}, _whose, _args),
    do: {:error, "#{id} acts for no one, so it can't make agents."}

  defp make(daemon, {id, principal}, whose, %{name: name, definition: definition}) do
    scope = %{
      Wardrik.as(daemon.wardrik, principal, actor: {:agent, id})
      | policy: policy(daemon.wardrik, id)
    }

    owner = choose_owner(whose, principal.id)

    input =
      definition
      |> JSON.encode!()
      |> JSON.decode!()
      |> Map.put("name", name)

    with :ok <- authorize(scope, owner),
         :ok <- authorize_person(whose, scope, owner),
         {:ok, record} <- create(daemon, scope, {owner, input}) do
      {:ok, %{"id" => record.id, "name" => record.name, "org" => record.org}}
    else
      {:error, %Error{message: message}} -> {:error, message}
    end
  end

  defp choose_owner(:own, owner), do: owner
  defp choose_owner(:org, owner), do: Owners.org(owner)

  defp authorize(scope, owner) do
    case Wardrik.Authorizer.authorize(scope, action: "agent.create", resource: {:agents, owner}) do
      :ok ->
        :ok

      {:error, _denied} ->
        {:error, Error.new(:forbidden, "You may not make agents for #{owner}.")}
    end
  end

  defp authorize_person(:own, _scope, _owner), do: :ok

  defp authorize_person(:org, scope, owner) do
    case Owners.person(scope.principal.id) do
      nil -> :ok
      _person -> authorize(%{scope | actor: nil}, owner)
    end
  end

  defp policy(wardrik, id) do
    scope = Agents.scope(wardrik: wardrik)

    case Wardrik.run(scope, "agent.definition", %{"agent" => id}) do
      {:ok, %{"definition" => %{"policy" => policy}}} -> policy
      _unbounded -> nil
    end
  end

  defp inherit(%{store: store}, scope, owner, %{"from" => from} = input) do
    given = Map.drop(input, ["name", "from"])

    with {:ok, original} <- find_original(store, owner, from),
         {:ok, %{"definition" => definition}} <-
           Wardrik.run(scope, "agent.definition", %{"agent" => original.id}) do
      copied =
        definition
        |> copy()
        |> Map.merge(given)

      {:ok, copied}
    end
  end

  defp inherit(_daemon, _scope, _owner, input), do: {:ok, Map.delete(input, "name")}

  defp find_original(store, owner, from) do
    org = Owners.org(owner)

    case AgentRecords.fetch(store, from) do
      {:ok, %{org: ^org} = original} ->
        {:ok, original}

      {:ok, _other} ->
        {:error, Error.new(:invalid_request, "Make it from an agent of #{org}.")}

      :error ->
        {:error, Error.new(:not_found, "There's no agent #{from} here.")}
    end
  end

  defp valid(input) do
    case JSV.validate(input, @input) do
      {:ok, input} -> {:ok, input}
      {:error, error} -> {:error, Error.new(:invalid_request, Exception.message(error))}
    end
  end

  defp an_owner_of_agents("deployment"),
    do: {:error, Error.new(:invalid_request, "An agent is an org's or a person's: give one.")}

  defp an_owner_of_agents(_owner), do: :ok

  defp create_record(%{wardrik: wardrik, store: store}, {owner, name}, from) do
    # A file's agent keeps its name, defined or not yet; a reload forgets it with its file.
    replaces = &(not AgentRecords.file?(&1) and Agents.gone?([wardrik: wardrik], &1))

    case AgentRecords.create(store,
           owner: owner,
           name: name,
           source: :api,
           from: from,
           replaces: replaces
         ) do
      {:ok, record} ->
        {:ok, record}

      {:error, {:taken, record}} ->
        {:error, Error.new(:conflict, "#{record.org} has an agent called #{name} already.")}
    end
  end

  # An agent that isn't defined has no record, so its name is free.
  defp define(%{store: store}, scope, record, definition) do
    with {:ok, definition} <- identify(store, record, definition),
         {:ok, snapshot} <-
           Wardrik.run(scope, "agent.define", Map.put(definition, "agent", record.id)) do
      {:ok, snapshot}
    else
      {:error, error} ->
        :ok = AgentRecords.delete(store, record)
        {:error, error}
    end
  end

  defp identify(store, record, definition) do
    case AgentRecords.replace_shared_names(store, record.org, definition) do
      {:ok, definition} -> {:ok, definition}
      {:error, why} -> {:error, Error.new(:invalid_request, why <> ".")}
    end
  end
end
