defmodule Wardrik.Resolver do
  @moduledoc """
  Assigns each agent to a user of your app, and says what the agent can use.

  In a web app, a request has a session. The session gives you the signed-in user, and the user gives
  you their team and their plan. An agent has no session, because it also works when nobody is signed
  in, such as on a schedule at 9:00. A resolver takes the session's place: Wardrik gives it an agent's
  ID, and your app returns the user that the agent belongs to.

  For example, Maria creates a support agent in your app, and your `agents` table stores her
  `user_id` with it. When the agent runs, the resolver looks up that row. The agent then has her
  team's MCP servers and the rules of her team's plan.

      defmodule MyApp.Agents do
        @behaviour Wardrik.Resolver

        @impl true
        def resolve(%Wardrik.Resolver.Request{agent: id}, _opts) do
          agent = MyApp.Repo.get!(MyApp.Agent, id)

          {:ok,
           %Wardrik.Resolved{
             principal: Wardrik.principal(agent.user_id),
             policy: MyApp.Billing.policy(agent.team),
             servers: Map.new(agent.team.servers, &{&1.name, &1.key})
           }}
        end
      end

  The agent's user isn't always the user who asks. Suppose Jon asks Maria's agent a question:

    * `Wardrik.Authorizer` decides whether Jon may ask. The resolver doesn't.
    * The agent has the tools, servers and rules that the resolver returns.
    * A tool that needs a credential, such as a GitHub sign-in, gets Jon's.
    * When a trigger asks, and no user does, a tool gets Maria's credential.

  While you try Wardrik, use `Wardrik.Resolver.Nobody`, which assigns no agent to a user.

  ## Related concepts

    * `Wardrik.Resolved` lists everything that a resolver can return.
    * `Wardrik.Authorizer` decides who may use the agent.
    * `Wardrik.Scope` carries the user who asks, who can be someone other than the agent's user.
    * `Wardrik.Credentials` gives a tool the sign-in of the user that it acts for.

  [Connect agents to your users](users-and-agents.md) builds a resolver step by step.

  ## When Wardrik calls it

  Wardrik resolves an agent as it's defined, starts or wakes, each turn, and for each notice.
  Call `Wardrik.refresh/2` to apply changes to awake agents. An error keeps the agent from
  starting:

      {:error, Wardrik.Error.new(:not_found, "There's no agent agt_scout here.")}
  """

  alias Wardrik.Error
  alias Wardrik.Principal
  alias Wardrik.Reason
  alias Wardrik.Resolved
  alias Wardrik.Resolver.Request

  @doc "Returns what the request's agent gets. See `Wardrik.Resolver.Request`."
  @callback resolve(Request.t(), opts :: term()) :: {:ok, Resolved.t()} | {:error, term()}

  @doc """
  Returns the names that people see for the agents `ids`, by ID. Leave out the agents that have none.

  Optional. Lists of agents ask for all their names at once. Without this callback, Wardrik resolves
  each agent and takes `"display_name"` from its `:defaults`. Implement it when one read finds many
  names.

      @impl true
      def names(ids, _opts), do: MyApp.Agents.list_names(ids)
  """
  @callback names(ids :: [String.t()], opts :: term()) :: %{String.t() => String.t()}

  @optional_callbacks names: 2

  @doc "Returns the names that the resolver gives the agents `ids`, by ID."
  @spec list_names(Wardrik.t(), [String.t()]) :: %{String.t() => String.t()}
  def list_names(%Wardrik{resolver: {module, opts}} = wardrik, ids) do
    if Code.ensure_loaded?(module) and function_exported?(module, :names, 2),
      do: module.names(ids, opts),
      else: resolve_names(wardrik, ids)
  end

  defp resolve_names(wardrik, ids) do
    for id <- ids,
        {:ok, %Resolved{defaults: %{"display_name" => name}}} <- [resolve_current(wardrik, id)],
        into: %{},
        do: {id, name}
  end

  @doc """
  Returns what the request's agent gets, with each policy built, or an error.
  """
  @spec resolve(Wardrik.t(), Request.t()) :: {:ok, Resolved.t()} | {:error, Error.t()}
  def resolve(%Wardrik{resolver: {module, opts}} = wardrik, %Request{agent: id} = request) do
    request
    |> module.resolve(opts)
    |> read(wardrik, id)
  end

  @doc "Returns what the agent `id` gets under its current definition."
  @spec resolve_current(Wardrik.t(), String.t()) :: {:ok, Resolved.t()} | {:error, Error.t()}
  def resolve_current(wardrik, id) do
    case Wardrik.Operations.Running.definition(wardrik, id) do
      {:ok, definition} -> resolve(wardrik, %Request{agent: id, definition: definition})
      {:error, _none} -> resolve(wardrik, %Request{agent: id})
    end
  end

  defp read({:ok, %Resolved{} = resolved}, wardrik, id) do
    unread = &unread(id, &1)

    with :ok <- principal(resolved.principal, unread),
         {:ok, policy} <- policy("policy", resolved.policy, unread),
         {:ok, policies} <- policies(wardrik, resolved.policies, unread),
         {:ok, servers} <- check_names("servers", resolved.servers, unread),
         {:ok, capabilities} <- read_capabilities(wardrik, resolved.capabilities, unread),
         {:ok, channels} <- check_names("channels", resolved.channels, unread),
         {:ok, workspaces} <- workspaces(resolved.workspaces, unread),
         :ok <- check_knowledge(resolved.knowledge, unread),
         {:ok, notify} <- targets(resolved.notify, unread) do
      {:ok,
       %{
         resolved
         | policy: policy,
           policies: policies,
           defaults: Wardrik.Type.json(resolved.defaults),
           middleware: List.wrap(resolved.middleware),
           servers: servers,
           capabilities: capabilities,
           channels: channels,
           workspaces: workspaces,
           notify: notify
       }}
    end
  end

  defp read({:error, %Error{} = error}, _wardrik, _id), do: {:error, error}

  defp read({:error, reason}, _wardrik, id),
    do: {:error, Error.new(:unavailable, "#{id} didn't resolve: #{Reason.message(reason)}")}

  defp principal(nil, _unread), do: :ok
  defp principal(%Principal{}, _unread), do: :ok
  defp principal(other, unread), do: {:error, unread.("its principal is #{inspect(other)}")}

  defp check_names(what, names, unread) when is_map(names) do
    if Enum.all?(names, fn {name, key} -> is_binary(name) and is_binary(key) end),
      do: {:ok, names},
      else: {:error, unread.("its #{what} map names to names")}
  end

  defp check_names(what, _names, unread), do: {:error, unread.("its #{what} map names to names")}

  defp workspaces(workspaces, unread) when is_map(workspaces) do
    if Enum.all?(workspaces, fn {id, access} -> is_binary(id) and access in [:read, :write] end),
      do: {:ok, workspaces},
      else: {:error, unread.("its workspaces map agent IDs to :read or :write")}
  end

  defp workspaces(_workspaces, unread),
    do: {:error, unread.("its workspaces map agent IDs to :read or :write")}

  defp check_knowledge(owners, unread) do
    if is_list(owners) and Enum.all?(owners, &is_binary/1),
      do: :ok,
      else: {:error, unread.("its knowledge lists owners")}
  end

  defp targets(notify, unread) when is_map(notify) do
    each(notify, fn name, target -> target(name, target, unread) end)
  end

  defp targets(_notify, unread), do: {:error, unread.("its notify map names to targets")}

  defp target(name, key, _unread) when is_binary(name) and is_binary(key), do: {:ok, key}

  defp target(name, target, unread) when is_binary(name) do
    case Wardrik.Notify.validate_target(target) do
      {:ok, target} -> {:ok, target}
      {:error, why} -> {:error, unread.("its notify target #{name}: #{why}")}
    end
  end

  defp target(_name, _target, unread), do: {:error, unread.("its notify map names to targets")}

  defp read_capabilities(wardrik, capabilities, unread) when is_map(capabilities) do
    names = Map.keys(capabilities)

    case Enum.find(names, &Map.has_key?(wardrik.capabilities, &1)) do
      nil -> each(capabilities, &read_capability(&1, &2, unread))
      name -> {:error, unread.("its capability #{name} has the name of one of the deployment's")}
    end
  end

  defp read_capabilities(_wardrik, _capabilities, unread),
    do: {:error, unread.("its capabilities map names to modules")}

  defp read_capability(name, module, _unread)
       when is_binary(name) and is_atom(module) and module != nil,
       do: {:ok, module}

  defp read_capability(name, {module, _opts} = entry, _unread)
       when is_binary(name) and is_atom(module) and module != nil,
       do: {:ok, entry}

  defp read_capability(_name, _entry, unread),
    do: {:error, unread.("its capabilities map names to modules")}

  defp policies(wardrik, policies, unread) do
    named = Map.new(policies, fn {name, rules} -> {to_string(name), rules} end)

    names = Map.keys(named)

    case Enum.find(names, &Map.has_key?(wardrik.policies, &1)) do
      nil -> each(named, &policy("policy #{&1}", &2, unread))
      name -> {:error, unread.("its policy #{name} has the name of one of the deployment's")}
    end
  end

  defp each(named, read) do
    read = Map.new(named, fn {name, value} -> {name, read.(name, value)} end)

    case Enum.find(read, &match?({_name, {:error, _error}}, &1)) do
      nil -> {:ok, Map.new(read, fn {name, {:ok, value}} -> {name, value} end)}
      {_name, error} -> error
    end
  end

  defp policy(_what, nil, _unread), do: {:ok, nil}

  defp policy(what, [first | _rest] = policies, unread) when not is_tuple(first) do
    read =
      policies
      |> Enum.with_index(1)
      |> Enum.map(fn {policy, n} -> policy("#{what} #{n}", policy, unread) end)

    case Enum.find(read, &match?({:error, _error}, &1)) do
      nil -> {:ok, Enum.map(read, fn {:ok, policy} -> policy end)}
      error -> error
    end
  end

  defp policy(_what, %Wardrik.Policy{} = policy, _unread), do: {:ok, policy}

  defp policy(what, rules, unread) when is_map(rules) do
    case Wardrik.Policy.decode(rules) do
      {:ok, policy} -> {:ok, policy}
      {:error, why} -> {:error, unread.("its #{what}: #{why}")}
    end
  end

  defp policy(what, rules, unread) do
    {:ok, Wardrik.Policy.new!(rules)}
  rescue
    error in ArgumentError -> {:error, unread.("its #{what}: #{Exception.message(error)}")}
  end

  defp unread(id, why), do: Error.new(:invalid_request, "#{id} doesn't resolve: #{why}.")
end
