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
    * A tool's results are labelled `"outside"` if its `tools/list` annotations say
      `openWorldHint: true`, because the tool returns content from outside, such as web pages or
      email. A worker can also label one result: its `CallToolResult`'s `_meta.labels` lists
      labels, such as `["outside"]`, that the result carries.
    * Results carry no other label, since a worker runs the app's own code. If Wardrik's
      `:trusted_workers` is `false`, every result is labelled `"outside"`.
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

    1. Offers its tools with `offer/3`, with the time it connected as `:since`.
    2. Gets each call as `{Wardrik.Workers, :call, call, name, arguments, meta}`.
    3. Answers with `answer/2`.
    4. Gets `{Wardrik.Workers, :cancel, call}` if Wardrik stops waiting.

  `meta` holds `agent`, the agent's ID, and `conversation`, `run`, `principal` and
  `idempotencyKey`. It holds `confirmed: true` when a person approved the call's confirmation,
  and `metadata`, the metadata that the app attached to the message that started the run.

  ## A worker's confirmation

  A worker can ask a person to confirm a call. It answers the call with a `CallToolResult` whose
  `_meta.confirmation` is the text the person reads. Give the result `isError: true` too, so that
  a server that doesn't read `confirmation` fails the call instead of running on.

    1. The call waits for a person on a `Wardrik.Tool.Confirmation`.
    2. If the person approves, Wardrik sends the call again, with the same `idempotencyKey`, and
       with `confirmed: true` in `meta`.
    3. If the person denies, the call fails with their reason, and the worker doesn't get it again.

  A worker refuses a call itself by answering with `isError: true` and the reason as its text.

  ## A call that a worker doesn't take

  A worker that answers a call with a JSON-RPC error didn't run it, such as a worker that is
  stopping or no longer has the tool.

    1. Wardrik sends the call to another worker that offers the tool, with the same
       `idempotencyKey`. Wardrik picks that worker at random from the workers it hasn't tried for
       the call, so each of them is as likely as any other. It does the same where a worker's
       connection has already closed.
    2. If every worker answers with an error, the model reads the last worker's error.
    3. If every worker's connection has closed, the call raises `Wardrik.Tool.UnavailableError`.

  A worker that stops lists no tools first, so that Wardrik sends it no new calls, then answers
  the calls it is running before it closes its connection.
  """

  @behaviour Wardrik.Capability

  alias Wardrik.Authorizer
  alias Wardrik.Context
  alias Wardrik.Instance
  alias Wardrik.Policy.Name
  alias Wardrik.Scope
  alias Wardrik.Tool.Confirmation
  alias Wardrik.Tool.UnavailableError
  alias Wardrik.Workers.Index
  alias Wardrik.Workers.LostError

  @group "workers"
  @prefix "workers__"
  @name ~r/^[A-Za-z0-9_-]{1,55}$/
  @timeout 60_000
  @hints ~w(readOnlyHint idempotentHint destructiveHint openWorldHint)

  @type call() :: {pid(), reference()}

  @doc """
  Offers tools, in MCP's `tools/list` shape, from the calling process until it exits.

  ## Options

    * `:since` - when the worker connected, in `System.system_time/0` units. Where workers of
      several principals offer a tool of the same name, the agent gets the tool of the worker that
      connected first. A worker that lists its tools again passes the same time to keep its place.
      The time of the call unless set.

  It returns once this node lists the offer. Other nodes list it soon after.
  """
  @spec offer(Scope.t(), term(), keyword()) :: :ok | {:error, term()}
  def offer(%Scope{wardrik: instance} = scope, listed, opts \\ []) do
    opts = Keyword.validate!(opts, [:since])
    name = Instance.name(instance)
    since = Keyword.get_lazy(opts, :since, &System.system_time/0)
    meta = %{scope: %{scope | wardrik: name}, tools: readable(listed), since: since}

    with :ok <- join(name, meta),
         do: Index.await(name, meta)
  end

  defp join(name, meta) do
    name
    |> group()
    |> Group.join(@group, meta)
  end

  @doc "Answers `call` with the worker's JSON-RPC `tools/call` response."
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

    subjects = allow(wardrik, id)

    wardrik.name
    |> Index.entries(subjects)
    |> Enum.filter(&offered_as?(&1, globs))
    |> Enum.group_by(fn entry -> entry.name end)
    |> Enum.map(fn {name, entries} -> tool(wardrik, name, keep_first_principal(entries)) end)
  end

  defp offered_as?(entry, globs), do: Enum.any?(globs, &Name.glob?(&1, entry.name))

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

  defp allow(wardrik, id) do
    subjects = Index.subjects(wardrik.name)

    decisions =
      subjects
      |> Enum.map(fn {_subject, scope} -> serve_request(wardrik, scope, id) end)
      |> Authorizer.authorize_many()

    for {subject, :ok} <- Enum.zip(subjects, decisions), do: subject
  end

  defp serve_request(wardrik, scope, id),
    do: {%{scope | wardrik: wardrik}, action: "agent.serve", resource: {:agent, id}}

  defp keep_first_principal([]), do: []

  defp keep_first_principal(entries) do
    first = Enum.min_by(entries, fn entry -> {entry.since, entry.principal} end)
    Enum.filter(entries, fn entry -> entry.principal == first.principal end)
  end

  defp tool(wardrik, name, entries) do
    offers =
      entries
      |> Enum.sort_by(fn entry -> entry.since end)
      |> Enum.flat_map(fn entry -> entry.tools end)

    [first | _rest] = offers

    annotations = annotations(offers, wardrik.trusted_workers)
    repeatable = annotations[:idempotent]

    Wardrik.Tool.new!(
      name: @prefix <> name,
      description: first["description"] <> "\n\nFrom a tool worker.",
      schema: first["inputSchema"],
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
      labels: labels(offers, trusted),
      timeout: longest_timeout(offers) + 5_000
    ] ++ smallest_limit(offers)
  end

  defp smallest_limit(offers) do
    limits = for %{"max_result_bytes" => bytes} <- offers, do: bytes

    case limits do
      [] -> []
      limits -> [max_result_bytes: Enum.min(limits)]
    end
  end

  defp longest_timeout(offers) do
    offers
    |> Enum.map(fn offer -> offer["timeout"] end)
    |> Enum.max()
  end

  defp labels(offers, true), do: label_open_world(Enum.any?(offers, &open_world?/1))
  defp labels(_offers, false), do: ["outside"]

  defp open_world?(offer), do: offer["annotations"]["openWorldHint"] == true

  defp label_open_world(true), do: ["outside"]
  defp label_open_world(false), do: []

  defp every?(offers, hint, holds \\ true),
    do: Enum.all?(offers, fn offer -> offer["annotations"][hint] == holds end)

  defp call(instance, name, arguments, %Context{agent_id: id} = context, repeatable) do
    wardrik = Instance.fetch!(instance)
    subjects = allow(wardrik, id)

    entries =
      instance
      |> Index.entries(subjects, name)
      |> keep_first_principal()

    pick = &Index.pick(instance, entries, &1)
    run = &ask(&1, &2, name, arguments, context)

    case pick.([]) do
      nil ->
        raise UnavailableError, "No worker offers #{name} now, so it didn't run."

      first ->
        first
        |> ask_each([], pick, run)
        |> lose(repeatable)
    end
  end

  defp ask_each({worker, offer}, tried, pick, run) do
    worker
    |> run.(offer)
    |> ask_next([worker | tried], pick, run)
  end

  defp ask_next({didnt_run, _message} = answer, tried, pick, run)
       when didnt_run in [:refused, :unavailable] do
    case pick.(tried) do
      nil -> answer
      next -> ask_each(next, tried, pick, run)
    end
  end

  defp ask_next(answer, _tried, _pick, _run), do: answer

  defp lose({:lost, message}, true), do: raise(LostError, message)
  defp lose({:lost, _message}, false), do: {:park, :in_doubt}
  defp lose({:refused, message}, _repeatable), do: {:error, message}
  defp lose({:unavailable, message}, _repeatable), do: raise(UnavailableError, message)
  defp lose(answer, _repeatable), do: answer

  defp ask(worker, %{"timeout" => timeout}, name, arguments, context) do
    ref = Process.monitor(worker)
    send(worker, {__MODULE__, :call, {self(), ref}, name, arguments, meta(context)})

    receive do
      {^ref, response} ->
        Process.demonitor(ref, [:flush])
        handle_answer(response, context)

      {:DOWN, ^ref, :process, _worker, :noproc} ->
        {:unavailable, "No worker offers #{name} now, so it didn't run."}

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
    |> Map.merge(mark_confirmed(context))
    |> Map.merge(read_caller_metadata(context.messages))
  end

  defp read_caller_metadata(messages) do
    messages
    |> Enum.reverse()
    |> Enum.find(fn message -> message.role == :user end)
    |> take_caller_metadata()
  end

  defp take_caller_metadata(%{metadata: %{metadata: %{} = caller}}), do: %{"metadata" => caller}
  defp take_caller_metadata(_message), do: %{}

  defp mark_confirmed(context) do
    if Confirmation.confirmed?(context), do: %{"confirmed" => true}, else: %{}
  end

  defp conversation(nil), do: %{}
  defp conversation(id), do: %{"conversation" => id}

  defp run(%WardrikCore.Span{trace: trace}), do: %{"run" => trace}
  defp run(nil), do: %{}

  defp principal(nil), do: %{}
  defp principal(%{id: id}), do: %{"principal" => id}

  defp handle_answer(%{"result" => %{"_meta" => %{"confirmation" => text}}}, context)
       when is_binary(text),
       do: {:park, Confirmation.new(text, labels: Context.labels(context))}

  defp handle_answer(%{"result" => %{"isError" => true} = result}, context),
    do: {:error, label(text(result), result), measure(context, result)}

  defp handle_answer(%{"result" => %{"structuredContent" => structured} = result}, context)
       when is_map(structured),
       do: {:ok, label(structured, result), measure(context, result)}

  defp handle_answer(%{"result" => %{} = result}, context),
    do: {:ok, label(text(result), result), measure(context, result)}

  defp handle_answer(%{"error" => %{"message" => message}}, _context) when is_binary(message),
    do: {:refused, message}

  defp handle_answer(_response, _context),
    do: {:error, "The worker answered with neither a result nor an error."}

  defp label(output, result) do
    result
    |> read_labels()
    |> put_labels(output)
  end

  defp read_labels(%{"_meta" => %{"labels" => labels}}) when is_list(labels),
    do: Enum.filter(labels, &is_binary/1)

  defp read_labels(_result), do: []

  defp put_labels([], output), do: output

  defp put_labels(labels, output),
    do: %ReqLLM.ToolResult{output: output, metadata: %{labels: Enum.uniq(labels)}}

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
