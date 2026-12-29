defmodule WardrikCore do
  @moduledoc """
  Runs agents as processes in your app. An agent can wait days for a person to answer, and it runs
  every model call and tool call through your code. With a backend that saves agents to disk, an
  agent keeps its conversation when your app restarts.

  Most apps use the package `wardrik` instead, which adds users, permissions, policies, triggers
  and chat apps on top of this one: see [Your first
  agent](https://hexdocs.pm/wardrik/getting-started.html). Use `wardrik_core` alone when you want
  only the agents, and your app does the rest.

  If you know `GenServer`, you know the shape: you start an agent under a supervisor, send it a
  message, and read its state.

      children = [
        {WardrikCore.Backends.MemoryStore, name: :agents},
        {WardrikCore, backend: {WardrikCore.Backends.MemoryStore, name: :agents}}
      ]

      Supervisor.start_link(children, strategy: :rest_for_one)

      {:ok, agent} =
        WardrikCore.start_agent(agent_id: "triage", model: "anthropic:claude-haiku-4-5")

      :ok = WardrikCore.ask(agent, "What's on fire?")
      WardrikCore.history(agent)

    * An agent runs one turn at a time. Tools come from `Wardrik.Capability` modules.
    * Every model call and tool call runs through `Wardrik.Middleware`.
    * To run more than one instance, give each child a `:name`, and pass it as `instance`.

  [Run agents](running-agents.html) goes through each part.
  """

  alias Wardrik.Context
  alias WardrikCore.Agent.State
  alias WardrikCore.Backends.Prefixed
  alias WardrikCore.Turn

  @typedoc "An agent's id and its conversation's, `nil` for the agent's own history."
  @type key() :: {String.t(), String.t() | nil}

  @typedoc "An agent's id, for its own history, or a `t:key/0` for one of its conversations."
  @type agent() :: String.t() | key()

  @typedoc "A model's price in US dollars per million tokens."
  @type price() :: [
          input: number(),
          output: number(),
          cache_read: number(),
          cache_write: number()
        ]

  @typedoc "Where a model's calls go: a model spec, its `base_url`, and the name of its API key."
  @type endpoint() :: [model: String.t(), base_url: String.t(), key: String.t()]

  @doc """
  Runs agents under your supervision tree.

      {WardrikCore, backend: {WardrikCore.Backends.MemoryStore, name: :agents}}

  ## Options

    * `:backend` - required. The durable_server backend agents are saved in.
    * `:name` - the instance's name. `WardrikCore` by default.
    * `:configure` - `{module, opts}`, a `WardrikCore.Configure` that gives an agent its settings
      as it loads.
    * `:prefix` - where agents are kept in the backend. `"wardrik/"` unless set. Instances on one
      node may share it, each with a backend of its own.

  Other options go to `DurableServer.Supervisor`.
  """
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    {name, opts} = Keyword.pop(opts, :name, __MODULE__)
    {configure, opts} = Keyword.pop(opts, :configure)

    spec =
      [prefix: "wardrik/", init_info: %{configure: configure}]
      |> Keyword.merge(opts)
      |> Keyword.merge(name: agents(name), backend: Keyword.fetch!(opts, :backend))
      |> Prefixed.options()
      |> DurableServer.Supervisor.child_spec()

    %{spec | id: name, start: {__MODULE__, :start_loaded, [spec.start]}}
  end

  @doc false
  @spec start_loaded({module(), atom(), [term()]}) :: Supervisor.on_start()
  def start_loaded({module, function, args}) do
    :ok = load_kept()
    apply(module, function, args)
  end

  @kept [:wardrik_core, :req_llm]

  defp load_kept do
    for {app, _description, _vsn} <- Application.loaded_applications(), kept?(app) do
      modules = Application.spec(app, :modules)
      Code.ensure_all_loaded(modules)
    end

    :ok
  end

  defp kept?(app),
    do: app in @kept or :wardrik_core in (Application.spec(app, :applications) || [])

  @agent_settings [:keep_reasoning, :idle_timeout, :sleep]

  @call_timeout 30_000

  @config [
    :instructions,
    :capabilities,
    :middleware,
    :timeout,
    :approval_timeout,
    :idle_timeout,
    :sleep,
    :max_rounds,
    :keep_reasoning,
    :retries,
    :model_options,
    :principal,
    :credentials,
    :keys,
    :events,
    :metadata,
    :prices,
    :endpoints
  ]

  @doc """
  Starts an agent, or loads it if it was saved before.

  A saved agent keeps its conversation and the turn it was in, not these options, so it's given
  them again here. See `WardrikCore.Configure` for agents that load by themselves, such as
  after a crash. A saved state that can't be read returns `{:error, {:unreadable, reason}}`.

  An agent that hasn't loaded and taken its options within 30 seconds returns
  `{:error, :timeout}`, and keeps loading. Many agents loading at once from one store, such as
  when thousands of sleeping agents wake together, can each take several seconds.

      {:ok, agent} =
        WardrikCore.start_agent(
          agent_id: "support",
          model: "anthropic:claude-haiku-4-5",
          instructions: "Answer customers' questions about their orders.",
          capabilities: [{MyApp.Orders, []}]
        )

  ## Options

    * `:agent_id` - required. Your ID for the agent.
    * `:model` - required. A model spec, such as `"anthropic:claude-haiku-4-5"`, or the name of one of
      `:endpoints`.
    * `:conversation` - your ID for one of the agent's conversations, with its own history.
      `nil`, the main history, by default.
    * `:instructions` - the system prompt. Never kept in the history.
    * `:capabilities` - modules that give the agent its tools. See `Wardrik.Capability`.
    * `:middleware` - wraps every step. See `Wardrik.Middleware`.
    * `:principal` - who the agent acts as. See `Wardrik.Principal`.
    * `:credentials` - where tools find a person's tokens. See `Wardrik.Credentials`.
    * `:keys` - where code finds API keys. See `Wardrik.Keys`.
    * `:events` - where events go. See `WardrikCore.Events`.
    * `:metadata` - your own data, passed to middleware. `%{}` by default.
    * `:timeout` - how long a turn may take, in milliseconds. `:infinity` by default.
    * `:approval_timeout` - how long a turn may wait on a person, in milliseconds. Every call
      still waiting then is rejected, as if a person had rejected it, with resume metadata
      `%{expired: true}`, and the turn goes on. Nothing is ever approved by waiting. `:infinity`
      by default.
    * `:idle_timeout` - how long the agent stays idle, with nothing queued, before it goes to
      sleep, in milliseconds. A sleeping agent is stopped, and its conversation stays saved, so
      it uses no memory until something wakes it. `:infinity`, never sleeping, by default.
    * `:sleep` - `{module, opts}`, a `WardrikCore.Sleep` that runs before the agent goes to sleep.
      `{WardrikCore.Sleep, []}`, which does nothing, by default.
    * `:max_rounds` - model calls per turn, or `:infinity`. `25` by default.
    * `:keep_reasoning` - whether the history keeps the model's reasoning after a turn ends.
      `false` by default: when a turn ends, its messages lose their reasoning, which the model
      needs only while the turn runs. Set it to `true` to keep the reasoning in the history and
      send it with later model calls.
    * `:retries` - see `WardrikCore.Retry`.
    * `:model_options` - `ReqLLM` options for every model call, such as
      `temperature: 0.2` or `finch_name: MyApp.Finch`. They merge over the defaults. Agents run
      unattended and a model may think for minutes, so a call waits up to five minutes for an
      answer, and as long on a stream gone quiet: `receive_timeout: 300_000` and
      `stream_idle_timeout: 300_000` unless set. A turn's `:timeout` bounds the whole.
    * `:prices` - US dollars per million tokens, by model spec, over the model catalog's.
      `%{}` by default.

          prices: %{"zai_coding_plan:glm-5.1" => [input: 1.54, output: 4.84]}

    * `:endpoints` - models by name, each called at its own `:base_url`, such as a local
      OpenAI-compatible server. `%{}` by default.

          endpoints: %{
            "local" => [model: "vllm:LFM3-1.7B", base_url: "http://localhost:9931/v1"],
            "proxy" => [model: "openai:gpt-5-mini", base_url: "https://proxy/v1", key: "PROXY_KEY"]
          }

      A `:model` naming one calls its model at its `:base_url`, with the key `:keys` gives for
      its `:key`, never its provider's own. Without a `:key`, or a key to give, it sends
      `"none"`. Prices go by its model. Middleware, such as a gateway's fallbacks, sees the
      name.
  """
  @spec start_agent(atom(), keyword()) :: {:ok, pid()} | {:error, term()}
  def start_agent(instance \\ __MODULE__, opts) do
    opts =
      opts
      |> Keyword.validate!([:agent_id, :model, :conversation | @config])
      |> Keyword.replace_lazy(:prices, &State.canonical_prices!/1)
      |> Keyword.replace_lazy(:endpoints, &State.canonical_endpoints!/1)

    ids = [agent_id: Keyword.fetch!(opts, :agent_id), conversation: opts[:conversation]]

    {agent_settings, settings} =
      opts
      |> Keyword.take(@config)
      |> Keyword.split(@agent_settings)

    context = Context.new(ids ++ settings)

    state =
      State.new(ids ++ [model: Keyword.fetch!(opts, :model), context: context] ++ agent_settings)

    child =
      {WardrikCore.Agent,
       key: durable({ids[:agent_id], ids[:conversation]}), initial_state: state}

    supervisor = agents(instance)

    # A saved agent loads without its settings, so it's given them here.
    with {:ok, {pid, _meta}} <-
           WardrikCore.Servers.start_child(supervisor, child, timeout: @call_timeout),
         :ok <- configure(pid, Keyword.drop(opts, [:agent_id, :conversation])),
         do: {:ok, pid}
  end

  @doc """
  Changes an agent's model or settings, from its next turn.

  Takes `:model` and the options of `start_agent/2`, except `:agent_id` and `:conversation`. A
  `:model` naming an endpoint comes with `:endpoints`.

  An agent loaded from a saved state reads it with them. If it can't, it keeps the state as it
  was, stops, and returns `{:error, {:unreadable, reason}}`.

  An agent that stopped before it answered returns `{:error, :not_running}`. Such an agent was
  just deleted and a lookup still found it, or its node went down, or it crashed, for example when
  its store dropped a read while thousands of agents loaded at once.

  An agent that doesn't answer within 30 seconds, such as one still loading its state from a busy
  store, returns `{:error, :timeout}`. The agent still takes the settings once it answers.
  """
  @spec configure(GenServer.server(), keyword()) ::
          :ok | {:error, {:unreadable, String.t()}} | {:error, :not_running} | {:error, :timeout}
  def configure(agent, opts) do
    GenServer.call(agent, {:configure, settings!(opts)}, @call_timeout)
  catch
    :exit, {:timeout, {GenServer, :call, _call}} ->
      {:error, :timeout}

    :exit, {_reason, {GenServer, :call, _call}} ->
      {:error, :not_running}
  end

  @doc false
  @spec settings!(keyword()) :: keyword()
  def settings!(opts) do
    opts =
      opts
      |> Keyword.validate!([:model | @config])
      |> Keyword.replace_lazy(:prices, &State.canonical_prices!/1)
      |> Keyword.replace_lazy(:endpoints, &State.canonical_endpoints!/1)

    endpoints = Keyword.get(opts, :endpoints, %{})
    Keyword.replace_lazy(opts, :model, &State.canonical_spec!(&1, endpoints))
  end

  @doc "Returns the key of every saved agent."
  @spec list(atom()) :: [key()]
  def list(instance \\ __MODULE__) do
    instance
    |> agents()
    |> save_keys("")
    |> Enum.flat_map(&key/1)
  end

  @doc """
  Returns the keys of the saved agent `agent_id` and of its saved conversations. It reads only that
  agent's keys, so its cost doesn't grow with the number of other agents.
  """
  @spec list(atom(), String.t()) :: [key()]
  def list(instance, agent_id) do
    under = durable({agent_id, nil})

    instance
    |> agents()
    |> save_keys(under)
    |> Enum.flat_map(&key/1)
    |> Enum.filter(&match?({^agent_id, _conversation}, &1))
  end

  @doc """
  Returns the running agent, or `nil`.

      WardrikCore.whereis("support")
      WardrikCore.whereis({"support", "C1"})
  """
  @spec whereis(atom(), agent()) :: pid() | nil
  def whereis(instance \\ __MODULE__, agent) do
    supervisor = agents(instance)

    case DurableServer.Supervisor.lookup(supervisor, durable(agent)) do
      {pid, _meta} -> pid
      nil -> nil
    end
  end

  @doc """
  Queues a message. Returns once it's stored. A running turn ends at its next step.

  If the agent hasn't stored the message within 30 seconds, for example when its store is busy,
  the call exits with `{:timeout, {GenServer, :call, _}}`. The agent may still store the message
  and answer it, so send it again with the same `:id`.

      :ok = WardrikCore.ask(agent, "Open an issue for the login bug.", %{principal: maria})

  ## Metadata

    * `:principal` - the `Wardrik.Principal` who asked. The turn acts for them.
    * `:id` - the message's ID. Generated by default. An agent remembers the IDs of its last 100
      messages. It ignores a message whose ID it remembers, and `ask/3` returns
      `{:error, :already_asked}`, so it's safe to send a message again.
    * `:sent_at` - the `DateTime` when it was sent. Now by default. The model sees it after the
      text, written `(Sent Thursday 2026-11-12 23:40 UTC.)`, so it knows the date.
    * `:context` - text that says what your app knows about what the person is doing, such as the
      page they are on. The model sees it after the text, marked as coming from the app. The message's
      text stays as the person wrote it.
    * `:call` - a tool call for the agent to make itself, such as `%{"name" => "read_file",
      "arguments" => %{"path" => "a.md"}}`. The message's turn makes the call without the model,
      through the middleware, so a policy decides it and a person may be asked first. The turn
      ends with the tool's result, without calling the model. The message is a turn of its own,
      so it isn't joined with other queued messages. Later turns see the message, the call and
      its result in the history. See `Wardrik.Context.direct_call/1`.
  """
  @spec ask(GenServer.server(), String.t(), map()) :: :ok | {:error, :already_asked}
  def ask(agent, text, metadata \\ %{}) when is_binary(text) and is_map(metadata),
    do: GenServer.call(agent, {:ask, text, metadata}, @call_timeout)

  @doc "Returns the agent's conversation."
  @spec history(GenServer.server()) :: [ReqLLM.Message.t()]
  def history(agent), do: GenServer.call(agent, :history)

  @doc """
  Returns the context the agent's next turn starts from, with its conversation as `messages`.

      context = WardrikCore.context(agent)
      summarizing = %{context | instructions: "Summarise this conversation.", tools: []}
      {:ok, summarized} = Wardrik.Context.run(summarizing, {:step, "summary"}, &WardrikCore.generate/1)

  Steps run through it pass the agent's middleware, and leave its conversation as it was.
  """
  @spec context(GenServer.server()) :: Context.t()
  def context(agent), do: GenServer.call(agent, :context)

  @doc """
  Returns what the agent is doing: `:idle`, `:running`, `:waiting` on `resume/3`, or `:due` to
  run a turn.
  """
  @spec status(GenServer.server()) :: :idle | :running | :waiting | :due
  def status(agent), do: GenServer.call(agent, :status)

  @doc """
  Returns when the agent stops waiting on a person and rejects the calls it waits on, or `nil`
  while it waits on nobody or its `approval_timeout` is `:infinity`.
  """
  @spec expires_at(GenServer.server()) :: DateTime.t() | nil
  def expires_at(agent), do: GenServer.call(agent, :expires_at)

  @doc "Stops the agent. It stays saved, and runs again when started."
  @spec stop(GenServer.server()) :: :ok
  def stop(agent), do: GenServer.call(agent, :stop)

  @doc """
  Returns the names of the cluster nodes agents run on, sorted. A node that left the cluster isn't
  listed, though its last heartbeat is still known.
  """
  @spec nodes(atom()) :: [String.t()]
  def nodes(instance \\ __MODULE__) do
    connected = Enum.map([node() | Node.list()], &Atom.to_string/1)

    instance
    |> agents()
    |> DurableServer.Supervisor.get_cluster_nodes()
    |> Map.keys()
    |> Enum.filter(&(&1 in connected))
    |> Enum.sort()
  end

  @doc """
  Returns each saved agent's key mapped to the node running it, or `nil` if it isn't running.

  It reads the list of saved keys and the running processes. It reads no agent's state, so it takes
  as long for large agents as for small ones.
  """
  @spec placements(atom()) :: %{key() => String.t() | nil}
  def placements(instance \\ __MODULE__) do
    placed =
      instance
      |> running()
      |> Map.new(&place/1)

    instance
    |> list()
    |> Map.new(&{&1, nil})
    |> Map.merge(placed)
  end

  @doc """
  Returns the process of each running agent, by key. It covers every node in the cluster.

      WardrikCore.running()
      #=> %{{"support", nil} => #PID<0.312.0>, {"support", "C1"} => #PID<12345.401.0>}
  """
  @spec running(atom()) :: %{key() => pid()}
  def running(instance \\ __MODULE__) do
    instance
    |> agents()
    |> DurableServer.Supervisor.global_members()
    |> Enum.flat_map(fn {durable, {pid, _meta}} ->
      durable
      |> key()
      |> Enum.map(&{&1, pid})
    end)
    |> Map.new()
  end

  @doc """
  Restarts the agent on the node `:to`, ending its turn.

      WardrikCore.move("triage", to: "wardrik@10.0.0.2")

  Returns `{:error, :no_such_node}` or `{:error, :not_found}`.

  If the move fails, an agent that was running starts again on the node it ran on, so a failed move
  never leaves the agent stopped. The move still returns the reason it failed. An agent that was
  asleep stays asleep.
  """
  @spec move(atom(), agent(), to: String.t()) :: {:ok, pid()} | {:error, term()}
  def move(instance \\ __MODULE__, agent, args) do
    with {:ok, target} <- node(Keyword.fetch!(args, :to), nodes(instance)),
         :ok <- save(instance, to_key(agent)) do
      supervisor = agents(instance)
      child = {WardrikCore.Agent, key: durable(agent), initial_state: %{}}
      source = DurableServer.Supervisor.lookup(supervisor, durable(agent))

      case WardrikCore.Servers.rehome_child(supervisor, child, target_node: target) do
        {:ok, {pid, _meta}} -> {:ok, pid}
        {:error, reason} -> restore(supervisor, child, source, reason)
      end
    end
  end

  defp restore(_supervisor, _child, nil, reason), do: {:error, reason}

  defp restore(supervisor, child, {pid, _meta}, reason) do
    _restored = WardrikCore.Servers.rehome_child(supervisor, child, target_node: node(pid))
    {:error, reason}
  end

  @doc "Stops the agent and deletes its saved state. Returns `:ok` if there's no such agent."
  @spec delete(atom(), agent()) :: :ok | {:error, term()}
  def delete(instance \\ __MODULE__, agent) do
    supervisor = agents(instance)

    case DurableServer.Supervisor.terminate_and_delete_child(supervisor, durable(agent)) do
      :ok -> :ok
      {:error, :not_found} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Stops the running tool call `call_id`. The model gets an error, and the turn goes on."
  @spec kill(GenServer.server(), String.t()) :: :ok | {:error, :not_running}
  def kill(agent, call_id) when is_binary(call_id), do: GenServer.call(agent, {:kill, call_id})

  @doc "Stops the running or parked turn. Returns `{:error, :idle}` if there's none."
  @spec interrupt(GenServer.server()) :: :ok | {:error, :idle}
  def interrupt(agent), do: GenServer.call(agent, :interrupt)

  @doc """
  Returns what the agent waits on, or `nil`.

  Parked tool calls return `{:tool_calls, [{call, outcome}]}`.
  """
  @spec get_parked(GenServer.server()) :: term() | nil
  def get_parked(agent), do: GenServer.call(agent, :parked)

  @doc """
  Resumes a parked turn, passing `input` to whatever parked it.

      WardrikCore.resume(agent, %{"call_1" => :approve}, %{by: maria})

    * Answer parked tool calls by ID, one at a time or together.
    * `metadata` is yours. It appears on the turn's `[:wardrik_core, :turn, :start]` event.
    * Returns `{:error, :not_parked}` if the agent isn't waiting.
  """
  @spec resume(GenServer.server(), term(), map()) :: :ok | {:error, :not_parked}
  def resume(agent, input, metadata \\ %{}) when is_map(metadata),
    do: GenServer.call(agent, {:resume, input, metadata})

  # What `ReqLLM.evaluate/4` takes of a model call's options. It refuses others, such as
  # `stream_idle_timeout`.
  @evaluate_options ~w(api_key base_url receive_timeout total_timeout max_retries
                       provider_options req_http_options)a

  @doc """
  Asks an evaluation `:model` the `:questions` about `:state`, from inside a turn.

      questions = %{"urgent" => %{type: :boolean, instructions: "Is this urgent?"}}

      {:ok, %{"urgent" => %{"probability" => p}}, measurements} =
        WardrikCore.evaluate(context,
          model: "typesafe:jev-latest",
          state: "The site is down.",
          questions: questions
        )

      context = Wardrik.Context.add_reported(context, measurements)

  Returns each answer by question name, and what the call used. Its span, the step
  `{:evaluate, model}`, reports what it used, so add it with `Wardrik.Context.add_reported/2`.
  The span's `"wardrik.evaluation.questions"` attribute holds each question's instructions by
  its name.
  """
  @spec evaluate(Context.t(),
          model: String.t(),
          state: String.t() | map(),
          questions: map()
        ) :: {:ok, map(), %{atom() => number()}} | {:error, term()}
  def evaluate(%Context{} = context, args) do
    model = Keyword.fetch!(args, :model)

    case WardrikCore.Telemetry.span(
           context,
           {:evaluate, model},
           &handle_evaluate(&1, model, args)
         ) do
      {:ok, %Context{response: {:ok, answers}} = evaluated} ->
        {:ok, answers, measure(context, evaluated)}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp handle_evaluate(context, model, args) do
    spec = Context.spec(context, model)
    all = Context.model_options(context, model)
    questions = Keyword.fetch!(args, :questions)
    texts = Map.new(questions, fn {name, question} -> {name, instructions(question)} end)
    context = Context.attribute(context, "wardrik.evaluation.questions", texts)

    with {:ok, response} <-
           ReqLLM.evaluate(
             spec,
             Keyword.fetch!(args, :state),
             questions,
             Keyword.take(all, @evaluate_options)
           ) do
      measured =
        response
        |> WardrikCore.Usage.count_prompt()
        |> WardrikCore.Usage.measurements(spec, context.prices)

      {:ok, %{Context.measure(context, measured) | response: {:ok, response.object}}}
    end
  end

  defp instructions(%{instructions: instructions}), do: instructions
  defp instructions(%{"instructions" => instructions}), do: instructions

  defp measure(%Context{measurements: before}, %Context{measurements: now}) do
    now
    |> Map.new(fn {key, amount} -> {key, amount - Map.get(before, key, 0)} end)
    |> Map.reject(fn {_key, amount} -> amount == 0 end)
  end

  @doc """
  Calls the context's model once, from inside a turn, through the middleware.

      summarizing = %{context | instructions: "Summarise this conversation.", tools: []}
      {:ok, summarized} = WardrikCore.generate(summarizing)
      ReqLLM.Response.text(summarized.response)
      #=> "The user asked about..."

  Returns the context with `response` set and the reply added to `messages`. Streams nothing.
  """
  @spec generate(Context.t()) :: Wardrik.Middleware.result()
  def generate(%Context{} = context), do: Turn.call_model(context)

  @doc """
  Runs `prompt` as one turn of a subagent, from inside a tool or middleware.

      {:ok, %{text: text, labels: labels}, measurements} =
        WardrikCore.subagent(context, "Find this week's releases.", name: "researcher")

    * Uses the caller's model, middleware and tools.
    * Returns `{:error, reason, measurements}` if it fails. Pass the measurements to
      `Wardrik.Context.measure/2`.
    * It can't wait for a person. A call that would park fails it.
    * It emits `[:wardrik_core, :subagent, _]` events in place of its own steps'. See
      `WardrikCore.Telemetry`.

  ## Options

    * `:name` - `"subagent"` by default. Set as the context's `subagent` while it runs.
    * `:instructions`, `:capabilities`, `:max_rounds` - replace the caller's.
    * `:except_tools` - tool names to leave out. `[]` by default.
    * `:timeout` - milliseconds before it fails with `:timeout`. `:infinity` by default.
  """
  @spec subagent(Context.t(), String.t(), keyword()) ::
          {:ok, %{text: String.t(), labels: [String.t()]}, map()} | {:error, term(), map()}
  def subagent(%Context{} = context, prompt, opts \\ []),
    do: WardrikCore.Subagent.run(context, prompt, opts)

  @doc """
  Runs one of the agent's tools from inside another tool. The call goes through the same steps as a
  call the model made.

      call = %Wardrik.ToolCall{id: "call_1.1", name: "read_file", arguments: %{"path" => "a.md"}}
      {:ok, message, measurements} = WardrikCore.call_tool(context, call)

    * It goes through the agent's middleware, so its policy decides the call, and it runs under
      the tool's timeout and retries.
    * Returns `:ok` or `:error`, with the tool result message the model would be shown, labels
      included. Add it to `context.messages` before the next call, so later decisions see its
      labels.
    * A call that would wait for a person fails, since a call inside a tool can't wait.
    * Pass the measurements to `Wardrik.Context.add_reported/2`: the call's own step reports them.
    * It runs with the context's `subagent` set, so middleware that meters spending counts it in
      the calling tool's step, once.
  """
  @spec call_tool(Context.t(), Wardrik.ToolCall.t()) ::
          {:ok | :error, ReqLLM.Message.t(), map()}
  def call_tool(%Context{} = context, %Wardrik.ToolCall{} = call),
    do: WardrikCore.ToolRunner.call_tool(context, call)

  @doc """
  Returns `model`'s price from the model catalog, in US dollars per million tokens, or `nil`.

      WardrikCore.price("anthropic:claude-haiku-4-5")
      #=> [input: 1.0, output: 5.0, cache_read: 0.1, cache_write: 1.25]
  """
  @spec price(LLMDB.Model.t() | String.t()) :: price() | nil
  def price(model), do: WardrikCore.Usage.price(model)

  @doc "Returns `model`'s context window in tokens, from the model catalog, or `nil`."
  @spec context_window(LLMDB.Model.t() | String.t()) :: pos_integer() | nil
  def context_window(model) do
    case ReqLLM.model(model) do
      {:ok, %LLMDB.Model{limits: %{context: window}}} when is_integer(window) -> window
      _unknown -> nil
    end
  end

  defp place({key, pid}) do
    node =
      pid
      |> node()
      |> to_string()

    {key, node}
  end

  defp node(node, nodes) do
    if node in nodes,
      do: {:ok, String.to_existing_atom(node)},
      else: {:error, :no_such_node}
  end

  defp save(instance, key) do
    if key in list(instance), do: :ok, else: {:error, :not_found}
  end

  defp to_key(agent_id) when is_binary(agent_id), do: {agent_id, nil}
  defp to_key({_agent_id, _conversation} = key), do: key

  @doc """
  Returns what kind of crash stopped the agent for good, and when, or `:error` if none did.

      WardrikCore.fetch_crash("triage")
      #=> {:ok, %{reason: "RuntimeError", at: ~U[2026-12-09 20:00:00.000Z]}}

  `reason` is only the crash's kind, such as `"RuntimeError"` or `"function_clause"`. The full
  reason can hold the agent's state, so it isn't returned. The log has it.

  An agent crashes for good after crashing too often in a short time. It isn't restarted on its
  own then. Starting it again, such as by asking it something, tries once more.

  This reads the agent's whole saved state, so call it for one agent at a time.
  """
  @spec fetch_crash(atom(), agent()) ::
          {:ok, %{reason: String.t(), at: DateTime.t() | nil}} | :error
  def fetch_crash(instance \\ __MODULE__, agent) do
    supervisor = agents(instance)
    key = durable(agent)

    case DurableServer.Supervisor.get_server_info(supervisor, key) do
      {:ok, %{status: :permanently_crashed, crash_history: [last | _earlier]}} ->
        at = DateTime.from_unix!(last.timestamp, :millisecond)
        kind = crash_kind(last.reason)
        {:ok, %{reason: kind, at: at}}

      {:ok, %{status: :permanently_crashed, crash_history: []}} ->
        {:ok, %{reason: "unknown", at: nil}}

      _not_crashed ->
        :error
    end
  end

  # The first name in the inspected reason: `{:function_clause, ...}` is "function_clause", and
  # `{%RuntimeError{...}, ...}` is "RuntimeError".
  @crash_kind ~r/^\{?\s*[%:]?([A-Za-z_][A-Za-z0-9_.]*)/

  defp crash_kind(reason) do
    case Regex.run(@crash_kind, reason) do
      [_match, kind] -> kind
      nil -> "unknown"
    end
  end

  @doc """
  Returns the key the agent's state is saved under in the instance's backend.

      WardrikCore.build_state_key({"acme.drafts", nil})
      #=> "wardrik/agents/acme.drafts"
  """
  @spec build_state_key(atom(), String.t() | {String.t(), String.t() | nil}) :: String.t()
  def build_state_key(instance \\ __MODULE__, agent) do
    %{prefix: prefix, storage_backend: %{state: backend}} =
      instance
      |> agents()
      |> DurableServer.Supervisor.__get_config__()

    Prefixed.prefix_key(backend, prefix <> durable(agent))
  end

  # DurableServer keys are binaries: each id is encoded on its own, so no id is ever split.
  defp durable(agent) do
    {agent_id, conversation} = to_key(agent)
    ids = Enum.reject([agent_id, conversation], &is_nil/1)
    Enum.map_join(["agents" | Enum.map(ids, &URI.encode_www_form/1)], "/", & &1)
  end

  # DurableServer's public listing reads every server's state, one read per key. Its backend
  # lists keys alone, so read that listing until DurableServer offers one.
  defp save_keys(supervisor, under) do
    %{storage_backend: backend, prefix: prefix} =
      DurableServer.Supervisor.__get_config__(supervisor)

    backend
    |> DurableServer.StorageBackend.list_all_objects_stream(prefix <> under,
      error_handler: fn _reason -> :halt end
    )
    |> Stream.map(fn %{key: key} -> String.replace_prefix(key, prefix, "") end)
  end

  defp key("agents/" <> encoded) do
    parts =
      encoded
      |> String.split("/")
      |> Enum.map(&URI.decode_www_form/1)

    case parts do
      [agent_id] -> [{agent_id, nil}]
      [agent_id, conversation] -> [{agent_id, conversation}]
    end
  end

  defp key(_other), do: []

  defp agents(instance), do: Module.concat(instance, Agents)
end
