defmodule Wardrik.Workers do
  @moduledoc """
  Tools offered by workers: programs that connect to Wardrik and run tool calls themselves.

      tools: ["workers/*"]

    * An agent gets the tools of every worker whose scope your authorizer lets `agent.serve` it.
    * `workers/NAME` gives an agent only the tool `NAME`. `NAME` can hold `*`, as in
      `workers/tickets_*`. In a capability entry, the `:tools` option lists the names. It
      defaults to `["*"]`.
    * The model sees each as `workers__<name>`.
    * A tool is gated unless every worker offering it marks it read-only.
    * Results are labelled `"outside"` unless Wardrik's `:trusted_workers` is `true`.
    * Wardrik waits 60 seconds for a call's answer, unless the worker's `tools/list` gives the
      tool `_meta.timeoutMs`, in milliseconds. A call that isn't answered in time is cancelled
      and counts as lost.
    * The model reads 64 KiB of an answer, unless the worker's `tools/list` gives the tool
      `_meta.maxResultBytes`. A longer answer keeps its start and end. Where several connections
      of a worker offer a tool, the smallest limit any of them gives applies.
    * A lost call is retried if the tool is read-only or idempotent. Otherwise it waits on a
      person as `:in_doubt`.
    * A call that no connected worker offers raises `Wardrik.Tool.UnavailableError`, because it
      didn't run. It's retried as the agent's `:retries` allow, whatever the tool's hints, so a
      worker that reconnects within that time runs it, with the same `idempotencyKey`. This holds
      for a call carried on after a restart too, before its worker has connected again.

  ## Serving a worker

  The process holding a worker's connection:

    1. Offers its tools with `offer/2`.
    2. Gets each call as `{Wardrik.Workers, :call, call, name, arguments, meta}`.
    3. Answers with `answer/2`.
    4. Gets `{Wardrik.Workers, :cancel, call}` if Wardrik stops waiting.

  `meta` holds `agent`, the agent's ID, and `conversation`, `run`, `principal` and
  `idempotencyKey`.

  ## App rules

  A worker can also answer app rules, which decide calls before they run. See
  `Wardrik.Policy.AppRule`. The process holding its connection:

    1. Offers the app rules' names with `offer_app_rules/2`.
    2. Gets each request as `{Wardrik.Workers, :decide, call, body}`, where `body` is the
       protocol's `call_decide` body.
    3. Answers with `answer/2`, giving the JSON-RPC response whose result is the protocol's
       `call_decision` body.
    4. Gets `{Wardrik.Workers, :cancel, call}` if Wardrik stops waiting.

  A worker answers an app rule for the agents your authorizer lets it `agent.serve`, as for its
  tools. Where several workers answer an app rule, one of them answers each request.
  """

  @behaviour Wardrik.Capability
  @behaviour Wardrik.Policy.AppRule

  alias Wardrik.Authorizer
  alias Wardrik.Context
  alias Wardrik.Instance
  alias Wardrik.Policy.AppRule
  alias Wardrik.Policy.Name
  alias Wardrik.Scope
  alias Wardrik.Tool.UnavailableError
  alias Wardrik.Workers.LostError

  @group "workers"
  @app_rules "app_rules"
  @prefix "workers__"
  @name ~r/^[A-Za-z0-9_-]{1,55}$/
  @timeout 60_000
  @hints ~w(readOnlyHint idempotentHint destructiveHint openWorldHint)

  @type call() :: {pid(), reference()}

  @doc """
  Offers tools, in MCP's `tools/list` shape, from the calling process until it exits.
  """
  @spec offer(Scope.t(), term()) :: :ok | {:error, term()}
  def offer(%Scope{wardrik: instance} = scope, listed) do
    group = group(instance)
    meta = %{scope: %{scope | wardrik: Instance.name(instance)}, tools: readable(listed)}
    Group.join(group, @group, Map.put(meta, :since, since(group)))
  end

  @doc """
  Offers the app rules named in `names` from the calling process until it exits, or until it
  offers others. An empty list offers none.
  """
  @spec offer_app_rules(Scope.t(), [String.t()]) :: :ok | {:error, term()}
  def offer_app_rules(%Scope{wardrik: instance} = scope, names) do
    group = group(instance)
    meta = %{scope: %{scope | wardrik: Instance.name(instance)}, app_rules: names}
    Group.join(group, @app_rules, meta)
  end

  @doc """
  Asks a worker that offers the app rule in `request` to decide the call, waiting `opts`'
  `:timeout` milliseconds. `opts`' `:wardrik` names the Wardrik.
  """
  @impl AppRule
  def decide(%AppRule.Request{} = request, opts) do
    wardrik =
      opts
      |> Keyword.fetch!(:wardrik)
      |> Instance.fetch!()

    case list_answering(wardrik, request) do
      [] -> {:error, "no tool worker answers it now"}
      workers -> ask_to_decide(Enum.random(workers), request, Keyword.fetch!(opts, :timeout))
    end
  end

  defp list_answering(wardrik, %AppRule.Request{app_rule: name, origin: origin}) do
    group = group(wardrik)

    for {worker, %{scope: scope, app_rules: names}} <- Group.members(group, @app_rules),
        name in names,
        serves?(wardrik, scope, origin.agent),
        do: worker
  end

  defp ask_to_decide(worker, request, timeout) do
    ref = Process.monitor(worker)
    send(worker, {__MODULE__, :decide, {self(), ref}, AppRule.Request.to_json(request)})

    receive do
      {^ref, response} ->
        Process.demonitor(ref, [:flush])
        read_decision(response)

      {:DOWN, ^ref, :process, _worker, _reason} ->
        {:error, "the tool worker went away before it answered"}
    after
      timeout ->
        Process.demonitor(ref, [:flush])
        send(worker, {__MODULE__, :cancel, {self(), ref}})
        {:error, "it didn't answer within #{timeout} milliseconds"}
    end
  end

  defp read_decision(%{"result" => answer}), do: AppRule.Request.read_decision(answer)

  defp read_decision(%{"error" => %{"message" => message}}) when is_binary(message),
    do: {:error, "the tool worker answered an error: #{message}"}

  defp read_decision(_response), do: {:error, "the tool worker's answer doesn't read"}

  @doc "Answers `call` with the worker's JSON-RPC response to `tools/call` or `calls/decide`."
  @spec answer(call(), map()) :: :ok
  def answer({caller, ref}, response) do
    send(caller, {ref, response})
    :ok
  end

  @doc false
  @spec group(atom() | Wardrik.t()) :: atom()
  def group(instance) do
    instance
    |> Instance.name()
    |> Module.concat(Workers)
  end

  @impl Wardrik.Capability
  def tools(%Context{agent_id: id}, opts) do
    wardrik =
      opts
      |> Keyword.fetch!(:wardrik)
      |> Instance.fetch!()

    globs =
      opts
      |> Keyword.get(:tools, ["*"])
      |> Enum.map(&Name.glob/1)

    wardrik
    |> handle_offer(id)
    |> Enum.filter(&offered_as?(&1, globs))
    |> Enum.group_by(fn offer -> offer.tool["name"] end)
    |> Enum.map(fn {name, offers} -> tool(wardrik, name, offers) end)
  end

  defp offered_as?(offer, globs), do: Enum.any?(globs, &Name.glob?(&1, offer.tool["name"]))

  defp readable(listed) when is_list(listed), do: Enum.flat_map(listed, &readable_tool/1)
  defp readable(_listed), do: []

  defp readable_tool(%{"name" => name} = tool) when is_binary(name) do
    with true <- Regex.match?(@name, name),
         {:ok, schema} <- schema(tool["inputSchema"]) do
      limit = read_max_result_bytes(tool)

      [
        Map.merge(limit, %{
          "name" => name,
          "description" => describe(tool["description"], tool["title"], name),
          "inputSchema" => schema,
          "annotations" => hints(tool["annotations"]),
          "timeout" => read_timeout(tool)
        })
      ]
    else
      _unreadable -> []
    end
  end

  defp readable_tool(_tool), do: []

  defp schema(nil), do: {:ok, %{"type" => "object", "properties" => %{}}}

  defp schema(%{"type" => "object"} = schema) do
    case JSV.build(schema) do
      {:ok, _root} -> {:ok, schema}
      {:error, _reason} -> :error
    end
  end

  defp schema(_schema), do: :error

  defp describe(description, _title, _name) when is_binary(description), do: description
  defp describe(_description, title, _name) when is_binary(title), do: title
  defp describe(_description, _title, name), do: name

  defp hints(%{} = annotations),
    do: Map.filter(annotations, fn {hint, holds} -> hint in @hints and is_boolean(holds) end)

  defp hints(_annotations), do: %{}

  defp read_timeout(%{"_meta" => %{"timeoutMs" => ms}}) when is_integer(ms) and ms > 0, do: ms
  defp read_timeout(_tool), do: @timeout

  defp read_max_result_bytes(%{"_meta" => %{"maxResultBytes" => bytes}})
       when is_integer(bytes) and bytes > 0,
       do: %{"max_result_bytes" => bytes}

  defp read_max_result_bytes(_tool), do: %{}

  defp since(group) do
    members = Group.local_members(group, @group)

    case List.keyfind(members, self(), 0) do
      {_worker, %{since: since}} -> since
      nil -> System.system_time()
    end
  end

  defp handle_offer(wardrik, id) do
    group = group(wardrik)

    offers =
      for {worker, %{scope: scope, tools: tools, since: since}} <- Group.members(group, @group),
          serves?(wardrik, scope, id),
          tool <- tools,
          do: %{worker: worker, principal: scope.principal.id, since: since, tool: tool}

    Enum.filter(offers, &first_offered?(&1, offers))
  end

  defp serves?(wardrik, scope, id),
    do:
      Authorizer.authorize(%{scope | wardrik: wardrik},
        action: "agent.serve",
        resource: {:agent, id}
      ) == :ok

  defp first_offered?(offer, offers) do
    first =
      offers
      |> Enum.filter(fn other -> other.tool["name"] == offer.tool["name"] end)
      |> Enum.min_by(fn other -> {other.since, other.principal} end)

    first.principal == offer.principal
  end

  defp tool(wardrik, name, [first | _rest] = offers) do
    annotations = annotations(offers, wardrik.trusted_workers)
    repeatable = annotations[:idempotent]

    Wardrik.Tool.new!(
      name: @prefix <> name,
      description: first.tool["description"] <> "\n\nFrom a tool worker.",
      schema: first.tool["inputSchema"],
      annotations: annotations,
      run: fn arguments, context -> call(wardrik.name, name, arguments, context, repeatable) end
    )
  end

  defp annotations(offers, trusted) do
    read_only = every?(offers, "readOnlyHint")

    [
      read_only: read_only,
      idempotent: read_only or every?(offers, "idempotentHint"),
      destructive: not read_only and not every?(offers, "destructiveHint", false),
      gated: not read_only,
      labels: labels(trusted),
      timeout: longest_timeout(offers) + 5_000
    ] ++ smallest_limit(offers)
  end

  defp smallest_limit(offers) do
    limits = for %{tool: %{"max_result_bytes" => bytes}} <- offers, do: bytes

    case limits do
      [] -> []
      limits -> [max_result_bytes: Enum.min(limits)]
    end
  end

  defp longest_timeout(offers) do
    offers
    |> Enum.map(fn offer -> offer.tool["timeout"] end)
    |> Enum.max()
  end

  defp labels(true), do: []
  defp labels(false), do: ["outside"]

  defp every?(offers, hint, holds \\ true),
    do: Enum.all?(offers, fn offer -> offer.tool["annotations"][hint] == holds end)

  defp call(instance, name, arguments, %Context{agent_id: id} = context, repeatable) do
    offers =
      for %{tool: %{"name" => ^name}} = offer <- handle_offer(Instance.fetch!(instance), id),
          do: offer

    case offers do
      [] ->
        raise UnavailableError, "No worker offers #{name} now, so it didn't run."

      offers ->
        offers
        |> Enum.random()
        |> ask(name, arguments, context)
        |> lose(repeatable)
    end
  end

  defp lose({:lost, message}, true), do: raise(LostError, message)
  defp lose({:lost, _message}, false), do: {:park, :in_doubt}
  defp lose(answer, _repeatable), do: answer

  defp ask(%{worker: worker, tool: %{"timeout" => timeout}}, name, arguments, context) do
    ref = Process.monitor(worker)
    send(worker, {__MODULE__, :call, {self(), ref}, name, arguments, meta(context)})

    receive do
      {^ref, response} ->
        Process.demonitor(ref, [:flush])
        handle_answer(response, context)

      {:DOWN, ^ref, :process, _worker, :noproc} ->
        raise UnavailableError, "No worker offers #{name} now, so it didn't run."

      {:DOWN, ^ref, :process, _worker, _reason} ->
        {:lost, "The worker running #{name} went away before it answered. It may have run."}
    after
      timeout ->
        Process.demonitor(ref, [:flush])
        send(worker, {__MODULE__, :cancel, {self(), ref}})
        {:lost, "#{name} didn't answer in time. It may have run."}
    end
  end

  defp meta(%Context{agent_id: id, step: {:tool_call, call}} = context) do
    %{"agent" => id, "idempotencyKey" => call.id}
    |> Map.merge(conversation(context.conversation))
    |> Map.merge(run(context.span))
    |> Map.merge(principal(Context.acting_for(context)))
  end

  defp conversation(nil), do: %{}
  defp conversation(id), do: %{"conversation" => id}

  defp run(%WardrikCore.Span{trace: trace}), do: %{"run" => trace}
  defp run(nil), do: %{}

  defp principal(nil), do: %{}
  defp principal(%{id: id}), do: %{"principal" => id}

  defp handle_answer(%{"result" => %{"isError" => true} = result}, context),
    do: {:error, text(result), measure(context, result)}

  defp handle_answer(%{"result" => %{"structuredContent" => structured} = result}, context)
       when is_map(structured),
       do: {:ok, structured, measure(context, result)}

  defp handle_answer(%{"result" => %{} = result}, context),
    do: {:ok, text(result), measure(context, result)}

  defp handle_answer(%{"error" => %{"message" => message}}, _context) when is_binary(message),
    do: {:error, message}

  defp handle_answer(_response, _context),
    do: {:error, "The worker answered with neither a result nor an error."}

  defp measure(context, %{"_meta" => %{"costUsd" => usd}}) when is_number(usd) and usd >= 0,
    do: Context.measure(context, :usd, usd)

  defp measure(context, _result), do: context

  defp text(%{"content" => content}) when is_list(content),
    do: Enum.map_join(content, "\n", &part/1)

  defp text(_result), do: ""

  defp part(%{"type" => "text", "text" => text}) when is_binary(text), do: text

  defp part(%{"type" => "resource", "resource" => %{"text" => text}}) when is_binary(text),
    do: text

  defp part(%{"type" => type}) when is_binary(type),
    do: "[A part of type #{type} isn't shown here.]"

  defp part(_part), do: "[A part that doesn't read isn't shown here.]"
end

defmodule Wardrik.Workers.LostError do
  @moduledoc "Raised when a worker goes away mid-call. The call may have run."
  defexception [:message]
end
