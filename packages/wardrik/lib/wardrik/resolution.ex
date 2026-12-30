defmodule Wardrik.Resolution do
  @moduledoc false

  alias Wardrik.Error
  alias Wardrik.Operations.Prices
  alias Wardrik.Operations.Running
  alias Wardrik.Resolved
  alias Wardrik.Resolver
  alias Wardrik.Resolver.Request
  alias Wardrik.Setup

  @rounds 25

  @doc """
  Returns the agent `id`'s start options, from its definition and what it resolves to.

  ## Options

    * `:policies` - named policies that replace the deployment's and the resolver's policies of
      the same names, such as `%{"coding" => policy}`. `%{}` unless set.
  """
  @spec resolve(Wardrik.t(), String.t(), map(), keyword()) ::
          {:ok, keyword()} | {:error, Error.t()}
  def resolve(wardrik, id, definition, opts \\ []) do
    replacing = Keyword.get(opts, :policies, %{})
    wardrik = Wardrik.Instance.read_model_settings(wardrik)

    with {:ok, resolved} <- Resolver.resolve(wardrik, %Request{agent: id, definition: definition}),
         :ok <- record_use(wardrik, resolved),
         {:ok, opts} <-
           wardrik
           |> within(resolved, replacing)
           |> handle_resolve(id, definition, resolved),
         do: {:ok, hold(opts, resolved)}
  end

  # Each server and notify target another owner keeps is used only where the authorizer allows it.
  # An agent that acts for no one is given what the resolver gives it.
  defp record_use(_wardrik, %Resolved{principal: nil}), do: :ok

  defp record_use(_wardrik, %Resolved{servers: servers, notify: notify})
       when map_size(servers) == 0 and map_size(notify) == 0,
       do: :ok

  defp record_use(wardrik, %Resolved{principal: principal, servers: servers, notify: notify}) do
    servers =
      for {name, key} <- servers,
          do:
            {Wardrik.Operations.Servers.owner(wardrik, key), {"mcp_server.use", :mcp_server},
             "server #{name}"}

    targets =
      for {name, target} <- notify,
          do:
            {Wardrik.Operations.NotifyTargets.owner(target),
             {"notify_target.use", :notify_target}, "notify target #{name}"}

    refused =
      for {owner, use, what} <- servers ++ targets,
          owner not in [nil, principal.id],
          not Wardrik.Owned.usable?(wardrik, principal, %{owner: owner}, use),
          do: "#{principal.id} may not use #{owner}'s #{what}."

    case refused do
      [] -> :ok
      refused -> {:error, Error.new(:invalid_request, Enum.join(refused, " "))}
    end
  end

  @doc "Returns `opts` held to the policy and middleware the agent resolved to."
  @spec hold(keyword(), Resolved.t()) :: keyword()
  def hold(opts, %Resolved{policy: policy, middleware: middleware}) do
    held = List.wrap(policy)

    opts
    |> Keyword.update(:policy, held, &(held ++ Setup.policies(&1)))
    |> Keyword.update(:middleware, middleware, &(&1 ++ middleware))
  end

  defp within(wardrik, %Resolved{policies: policies} = resolved, replacing),
    do: %{
      wardrik
      | capabilities: Map.merge(wardrik.capabilities, resolved.capabilities),
        policies:
          wardrik.policies
          |> Map.merge(policies)
          |> Map.merge(replacing),
        defaults: Map.merge(wardrik.defaults, resolved.defaults)
    }

  # Every check runs, so a definition's problems come back together.
  defp handle_resolve(wardrik, id, definition, resolved) do
    definition = Map.merge(wardrik.defaults, definition)
    servers = resolved.servers

    checked = [
      triggers: triggers(wardrik, definition),
      model: model(wardrik, definition),
      capabilities: capabilities(wardrik, servers, definition),
      workspace:
        Wardrik.Workspace.Agents.resolve(wardrik,
          agent: id,
          definition: definition,
          workspaces: resolved.workspaces,
          files: files?(wardrik, definition),
          mounts: {Wardrik.Digest, wardrik: wardrik.name, agent: id}
        ),
      channels: channels(wardrik, Map.get(definition, "channels", [])),
      notify: Wardrik.Notify.check(wardrik, resolved.notify, definition),
      compaction: compaction(wardrik, definition["compaction"]),
      policy: policy(wardrik, definition["policy"]),
      boundary: policy(wardrik, Wardrik.Definitions.boundary(wardrik, id))
    ]

    shared = [store: wardrik.store, owners: knowledge(definition, resolved.knowledge)]

    with {:ok, got} <- all(checked) do
      {:ok,
       [
         agent_id: id,
         model: got.model,
         instructions: definition["instructions"],
         capabilities:
           got.capabilities ++
             got.workspace[:capabilities] ++
             [
               {Wardrik.Workspace.Knowledge, shared},
               Wardrik.SurfaceTools,
               {Wardrik.Workflows.Outputs, wardrik.name},
               {Wardrik.Suggestions.Tool, wardrik.name}
             ] ++
             tool_groups(definition),
         middleware:
           got.workspace[:middleware] ++
             [
               {Wardrik.Workspace.Conventions, shared},
               {Wardrik.Today, timezone: timezone(wardrik, definition)},
               {Wardrik.MCP.Loader, mcp: Wardrik.mcp(wardrik)}
             ] ++ got.compaction,
         retries: retries(definition["retries"]),
         model_options: model_options(definition["model_options"]),
         principal: resolved.principal,
         prices: Prices.all(wardrik),
         policy: Enum.reject([got.boundary, gating(got.policy)], &is_nil/1),
         timeout: seconds(definition["timeout"]),
         approval_timeout:
           definition
           |> Map.get("approval_timeout", wardrik.approval_timeout)
           |> seconds(),
         idle_timeout: idle_timeout(wardrik, id, definition),
         sleep: choose_sleep(wardrik, id, definition),
         max_rounds: rounds(definition["max_iterations"]),
         keep_reasoning: Map.get(definition, "keep_reasoning", false)
       ]}
    end
  end

  defp choose_sleep(wardrik, id, definition) do
    if digest?(wardrik, id, definition),
      do: {Wardrik.Digest, wardrik.name},
      else: {WardrikCore.Sleep, []}
  end

  defp knowledge(%{"knowledge" => false}, _owners), do: []
  defp knowledge(_definition, owners), do: owners

  defp tool_groups(%{"tools_on_demand" => false}), do: []
  defp tool_groups(_definition), do: [Wardrik.ToolGroups]

  # An invalid request names each problem. Anything else, such as a store that is down, comes back
  # alone.
  defp all(checked) do
    case for({_check, {:error, error}} <- checked, do: error) do
      [] ->
        {:ok, Map.new(checked, fn {check, result} -> {check, value(result)} end)}

      errors ->
        case Enum.find(errors, &(&1.type != :invalid_request)) do
          nil -> {:error, Error.new(:invalid_request, Enum.map_join(errors, " ", & &1.message))}
          error -> {:error, error}
        end
    end
  end

  defp value(:ok), do: nil
  defp value({:ok, value}), do: value

  @doc """
  Refreshes the awake agents `ids`, or all of them. Returns a line for each failure.
  """
  @spec refresh(Wardrik.t(), [String.t()] | :all) :: [String.t()]
  def refresh(wardrik, ids) do
    agents = Wardrik.agents(wardrik)

    for {agent, _conversation} = key <- WardrikCore.list(agents),
        refreshing?(ids, agent),
        Running.whereis(wardrik, key) != nil,
        {:error, error} <- [handle_refresh(wardrik, key)],
        do: "#{Running.describe(key)}: #{error.message}"
  end

  defp refreshing?(:all, _agent), do: true
  defp refreshing?(ids, agent), do: agent in ids

  defp handle_refresh(wardrik, {agent, conversation}) do
    with {:ok, definition} <- Running.definition(wardrik, agent),
         {:ok, opts} <- resolve(wardrik, agent, definition),
         do: Running.bring(wardrik, Running.put_conversation(opts, conversation))
  end

  @doc """
  Returns the time zone the agent `definition` works in: its `"timezone"`, the one in Wardrik's
  `:defaults`, or Wardrik's `:timezone`.
  """
  @spec timezone(Wardrik.t(), map()) :: String.t()
  def timezone(wardrik, definition) do
    wardrik.defaults
    |> Map.merge(definition)
    |> Map.get("timezone", wardrik.timezone)
  end

  @doc "Returns `:ok` if the trigger in `fields` is valid for the agent `definition`."
  @spec trigger(Wardrik.t(), map(), map(), pos_integer()) :: :ok | {:error, Error.t()}
  def trigger(wardrik, definition, fields, index) do
    definition = Map.merge(wardrik.defaults, definition)
    files? = files?(wardrik, definition)

    check_trigger(wardrik, fields, index, files?)
  end

  defp check_trigger(wardrik, fields, index, files?) do
    sources = Wardrik.Triggers.sources(wardrik.triggers)

    with :ok <- prompt(fields, files?) do
      case Wardrik.Triggers.Trigger.decode(fields, sources: sources, index: index) do
        {:ok, _trigger} -> :ok
        {:error, why} -> {:error, Error.new(:invalid_request, "A trigger doesn't read: #{why}.")}
      end
    end
  end

  @doc "Returns the servers the definition names that aren't resolved or are down."
  @spec missing(Wardrik.t(), String.t(), map()) :: [String.t()]
  def missing(wardrik, id, definition) do
    servers =
      case Resolver.resolve(wardrik, %Request{agent: id, definition: definition}) do
        {:ok, resolved} -> resolved.servers
        {:error, _error} -> %{}
      end

    mcp = Wardrik.mcp(wardrik)

    tools = list_tools(wardrik, definition)

    for tool <- handle_expand(wardrik, servers, tools),
        {:server, name} <- [parse_name(wardrik, tool)],
        Wardrik.MCP.tools(nil,
          name: mcp,
          servers: Wardrik.MCP.Capability.pick_servers(mcp, servers, names: [name])
        ) == [],
        do: tool
  end

  @doc "Returns how long the agent `id` idles before it sleeps, in milliseconds, or `:infinity`."
  @spec idle_timeout(Wardrik.t(), String.t(), map()) :: pos_integer() | :infinity
  def idle_timeout(wardrik, id, definition),
    do: seconds(setting(wardrik, id, definition, "idle_timeout", wardrik.idle_timeout))

  @doc "Returns whether the agent `id` writes a digest of each conversation before it sleeps."
  @spec digest?(Wardrik.t(), String.t(), map()) :: boolean()
  def digest?(wardrik, id, definition) do
    defaults = defaults(wardrik, id, definition)
    definition = Map.merge(defaults, definition)
    files?(wardrik, definition) and Map.get(definition, "digest", true)
  end

  @doc """
  Returns the names that people see for agents, by ID. `definitions` has the agents' definitions, by
  ID. An agent's name is its definition's `"display_name"`, or else the one that its
  `Wardrik.Resolver` or Wardrik's `:defaults` give. An agent that has none is left out.
  """
  @spec read_display_names(Wardrik.t(), %{String.t() => map()}) :: %{String.t() => String.t()}
  def read_display_names(wardrik, definitions) do
    own = for {id, %{"display_name" => name}} <- definitions, into: %{}, do: {id, name}

    unnamed =
      definitions
      |> Map.drop(Map.keys(own))
      |> Map.keys()

    wardrik
    |> list_default_names(unnamed)
    |> Map.merge(own)
  end

  defp list_default_names(_wardrik, []), do: %{}

  defp list_default_names(%{defaults: defaults} = wardrik, ids) do
    shared = for %{"display_name" => name} <- [defaults], id <- ids, into: %{}, do: {id, name}
    names = Resolver.list_names(wardrik, ids)
    Map.merge(shared, names)
  end

  defp setting(wardrik, id, definition, key, default),
    do: Map.get(definition, key, Map.get(defaults(wardrik, id, definition), key, default))

  defp defaults(wardrik, id, definition) do
    case Resolver.resolve(wardrik, %Request{agent: id, definition: definition}) do
      {:ok, resolved} -> Map.merge(wardrik.defaults, resolved.defaults)
      {:error, _error} -> wardrik.defaults
    end
  end

  defp triggers(wardrik, definition) do
    files? = files?(wardrik, definition)

    definition
    |> Map.get("triggers", [])
    |> Enum.with_index(1)
    |> Enum.map(fn {fields, index} -> check_trigger(wardrik, fields, index, files?) end)
    |> join()
  end

  defp prompt(%{"prompt_file" => _file, "prompt" => _prompt}, _files?),
    do:
      {:error, Error.new(:invalid_request, "A trigger has a prompt or a prompt_file, not both.")}

  defp prompt(%{"prompt_file" => _file}, false),
    do:
      {:error,
       Error.new(
         :invalid_request,
         "A trigger's prompt_file names a file, and tools names no files to read it with."
       )}

  defp prompt(%{"prompt_file" => file}, true) do
    case Wardrik.Workspace.Path.normalize(file) do
      {:ok, _path} -> :ok
      {:error, why} -> {:error, Error.new(:invalid_request, "A trigger's prompt_file: #{why}.")}
    end
  end

  defp prompt(_fields, _files?), do: :ok

  # A model the catalog doesn't list may still be served, such as a fine-tune or a model
  # behind a gateway, so only what can never work is refused.
  defp model(%{endpoints: endpoints}, %{"model" => model}) when is_map_key(endpoints, model),
    do: {:ok, model}

  defp model(_wardrik, %{"model" => model}) when is_binary(model) do
    case ReqLLM.model(model) do
      {:ok, _model} -> {:ok, model}
      {:error, _reason} -> {:error, Error.new(:invalid_request, check_model(model))}
    end
  end

  defp model(_wardrik, %{"model" => model}),
    do: {:error, Error.new(:invalid_request, "#{inspect(model)} isn't a model.")}

  defp model(_wardrik, _definition),
    do: {:error, Error.new(:invalid_request, "A definition names a model.")}

  defp check_model(model) do
    case String.split(model, ":", parts: 2) do
      [provider, _id] ->
        "#{model} isn't a model: there's no provider #{provider}. Models are named as provider:model, such as anthropic:claude-haiku-4-5."

      [_id] ->
        "#{model} isn't a model or an endpoint. Models are named as provider:model, such as anthropic:claude-haiku-4-5."
    end
  end

  defp rounds(nil), do: @rounds
  defp rounds("infinity"), do: :infinity
  defp rounds(rounds) when is_integer(rounds), do: rounds

  defp capabilities(wardrik, servers, definition) do
    tools = list_tools(wardrik, definition)

    named =
      wardrik
      |> handle_expand(servers, tools)
      |> Enum.map(&parse_name(wardrik, &1))

    with :ok <- join(named), do: {:ok, entries(wardrik, definition, named)}
  end

  defp join(results) do
    case for({:error, error} <- results, do: error.message) do
      [] -> :ok
      messages -> {:error, Error.new(:invalid_request, Enum.join(messages, " "))}
    end
  end

  defp handle_expand(wardrik, servers, tools),
    do: Enum.flat_map(tools, &expand(wardrik, servers, &1))

  defp expand(wardrik, servers, "*") do
    names = Map.keys(servers)

    Map.keys(wardrik.capabilities) ++
      Enum.map(names, &"#{&1}/*") ++ ["servers/*", "workers/*", "files"]
  end

  defp expand(_wardrik, _servers, tool), do: [tool]

  defp parse_name(_wardrik, "servers/*"), do: :all_servers
  defp parse_name(_wardrik, "files"), do: :files

  defp parse_name(wardrik, "agents/*"),
    do: {:capability, {Wardrik.AgentTools, wardrik: wardrik.name, reach: :agents}}

  defp parse_name(wardrik, "self/*"),
    do: {:capability, {Wardrik.AgentTools, wardrik: wardrik.name, reach: :self}}

  defp parse_name(_wardrik, "workers/" <> glob), do: {:worker, glob}

  defp parse_name(wardrik, "ops/read"),
    do: {:capability, {Wardrik.OperationTools, wardrik: wardrik.name, operations: :read}}

  defp parse_name(wardrik, "ops/" <> id) do
    if Wardrik.OperationTools.offered?(id),
      do: {:capability, {Wardrik.OperationTools, wardrik: wardrik.name, operations: id}},
      else:
        {:error, Error.new(:invalid_request, "There's no operation #{id} an agent can be given.")}
  end

  defp parse_name(wardrik, tool) do
    case {Map.fetch(wardrik.capabilities, tool), String.split(tool, "/")} do
      {{:ok, entry}, _parts} -> {:capability, entry}
      {:error, [name, "*"]} when name != "" -> {:server, name}
      {:error, _parts} -> {:error, Error.new(:invalid_request, "There's no tool #{tool} here.")}
    end
  end

  defp entries(wardrik, definition, named) do
    capabilities = for {:capability, entry} <- named, uniq: true, do: entry
    servers = for {:server, name} <- named, uniq: true, do: name
    workers = for {:worker, glob} <- named, uniq: true, do: glob
    all = :all_servers in named

    capabilities
    |> add_servers(wardrik, definition, servers, all)
    |> add_workers(wardrik, workers)
  end

  defp add_servers(entries, _wardrik, _definition, [], false), do: entries

  defp add_servers(entries, wardrik, definition, servers, all) do
    opts = [
      mcp: Wardrik.mcp(wardrik),
      wardrik: wardrik.name,
      definition: definition,
      names: servers,
      all: all
    ]

    entries ++ [{Wardrik.MCP.Capability, opts}]
  end

  defp add_workers(entries, _wardrik, []), do: entries

  defp add_workers(entries, wardrik, globs),
    do: entries ++ [{Wardrik.Workers, wardrik: wardrik.name, tools: globs}]

  defp files?(wardrik, definition) do
    tools = list_tools(wardrik, definition)
    "files" in tools or "*" in tools
  end

  defp list_tools(wardrik, definition) do
    tools = Map.get(definition, "tools", [])
    Wardrik.ToolSets.expand(wardrik.tool_sets, tools)
  end

  defp retries(nil), do: []
  defp retries(settings), do: for({key, value} <- settings, do: retry_setting(key, value))

  defp retry_setting("attempts", attempts), do: {:attempts, attempts}
  defp retry_setting("max_wait", seconds), do: {:max_wait, :timer.seconds(seconds)}
  defp retry_setting("on_exhausted", "ask"), do: {:on_exhausted, :ask}
  defp retry_setting("on_exhausted", "fail"), do: {:on_exhausted, :fail}

  # Only these keys: other options, such as base_url, would send the deployment's keys elsewhere.
  defp model_options(nil), do: []
  defp model_options(options), do: for({key, value} <- options, do: model_option(key, value))

  defp model_option("temperature", value), do: {:temperature, value}
  defp model_option("top_p", value), do: {:top_p, value}
  defp model_option("max_tokens", value), do: {:max_tokens, value}
  defp model_option("reasoning_effort", value), do: {:reasoning_effort, effort(value)}
  defp model_option("receive_timeout", value), do: {:receive_timeout, :timer.seconds(value)}

  defp model_option("stream_idle_timeout", value),
    do: {:stream_idle_timeout, :timer.seconds(value)}

  defp model_option("total_timeout", value), do: {:total_timeout, :timer.seconds(value)}

  @efforts ~w(none minimal low medium high xhigh max default)
  defp effort(value) when value in @efforts, do: String.to_existing_atom(value)

  defp compaction(_wardrik, false), do: {:ok, []}
  defp compaction(_wardrik, nil), do: {:ok, [{Wardrik.Compaction, []}]}

  defp compaction(wardrik, %{"model" => _model} = settings) do
    with {:ok, _model} <- model(wardrik, settings), do: {:ok, read_compaction(settings)}
  end

  defp compaction(_wardrik, settings), do: {:ok, read_compaction(settings)}

  defp read_compaction(settings),
    do: [{Wardrik.Compaction, Enum.map(settings, &compaction_option/1)}]

  defp compaction_option({"at", at}), do: {:at, at}
  defp compaction_option({"keep", keep}), do: {:keep, keep}
  defp compaction_option({"window", window}), do: {:window, window}
  defp compaction_option({"model", model}), do: {:model, model}

  defp compaction_option({"model_options", options}),
    do: {:model_options, model_options(options)}

  defp gating(nil), do: Wardrik.Policy.new!(default: [gated: :ask])

  # Gating only tightens: a stricter default, such as deny, still decides gated tools.
  defp gating(%Wardrik.Policy{by_annotation: by_annotation, default: default} = policy) do
    gated = Enum.min_by([:ask, default], &Wardrik.Policy.Decision.strictness/1)
    %{policy | by_annotation: Map.put_new(by_annotation, "gated", gated)}
  end

  defp channels(wardrik, names) do
    names
    |> Enum.filter(&(Wardrik.Operations.Channels.find(wardrik, &1) == :error))
    |> Enum.map(&{:error, Error.new(:invalid_request, "There's no channel #{&1} here.")})
    |> join()
  end

  defp policy(_wardrik, nil), do: {:ok, nil}

  defp policy(wardrik, name) when is_binary(name) do
    case Map.fetch(wardrik.policies, name) do
      {:ok, policy} -> {:ok, policy}
      :error -> {:error, Error.new(:invalid_request, "There's no policy #{name} here.")}
    end
  end

  defp policy(wardrik, rules) do
    case Wardrik.Policy.decode(rules, timezone: wardrik.timezone) do
      {:ok, policy} ->
        {:ok, policy}

      {:error, message} ->
        {:error, Error.new(:invalid_request, "The policy doesn't read: #{message}")}
    end
  end

  defp seconds(nil), do: :infinity
  defp seconds("infinity"), do: :infinity
  defp seconds(:infinity), do: :infinity
  defp seconds(seconds), do: round(seconds * 1000)
end
