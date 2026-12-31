defmodule WardrikCore.ToolRunner do
  @moduledoc false
  alias Wardrik.Context
  alias Wardrik.Resume
  alias Wardrik.Tool
  alias Wardrik.Tool.Challenge
  alias Wardrik.Tool.Confirmation
  alias Wardrik.Tool.UnavailableError
  alias Wardrik.ToolCall
  alias WardrikCore.Event
  alias WardrikCore.InDoubt
  alias WardrikCore.Retry
  alias WardrikCore.Stored.Term

  @timeout :timer.minutes(3)
  @max_result_bytes 64 * 1024
  @max_concurrency 8

  @type outcome :: {:ok, term()} | {:error, term()} | {:park, term()}

  @doc """
  Puts the tools of the context's capabilities in the context.
  """
  @spec load_tools(Context.t()) :: Context.t()
  def load_tools(%Context{} = context) do
    tools =
      Enum.flat_map(context.capabilities, fn entry ->
        {module, opts} = Context.entry(entry)
        module.tools(context, opts)
      end)

    %{context | tools: tools}
  end

  @doc """
  Runs `calls` and answers each, in order. Adds what they measured to the context.

  As each call finishes, its answer goes to the context's `on_call`, which saves it. A call that
  waits on a person has no answer yet. A `read_only` call's answer isn't saved, because running the
  call again does no harm.
  """
  @spec run(Context.t(), [ToolCall.t()], keyword()) :: {[{ToolCall.t(), outcome()}], Context.t()}
  def run(%Context{} = context, calls, opts \\ []) do
    ran = run_each(%{context | measurements: %{}}, calls, opts)
    results = Enum.map(ran, fn {call, outcome, _measured} -> {call, outcome} end)

    measured =
      Enum.reduce(ran, context, fn {_call, _outcome, measured}, context ->
        Context.measure(context, measured)
      end)

    {results, measured}
  end

  defp run_each(context, calls, opts) do
    # It lives as long as these calls, and is stopped with them.
    # credo:disable-for-next-line Wardrik.Credo.Check.SupervisedProcesses
    {:ok, supervisor} = Task.Supervisor.start_link()

    try do
      supervisor
      |> stream(context, calls, opts)
      |> Stream.map(fn {:ok, ran} -> ran end)
      |> Stream.each(fn {_index, ran} -> finish(context, ran) end)
      |> Enum.sort_by(fn {index, _ran} -> index end)
      |> Enum.map(fn {_index, ran} -> ran end)
    after
      Supervisor.stop(supervisor)
    end
  end

  defp stream(supervisor, context, calls, opts) do
    resume = Keyword.get(opts, :resume, %{})

    Task.Supervisor.async_stream_nolink(
      supervisor,
      Enum.with_index(calls),
      fn {call, index} ->
        context = %{context | resume: Map.get(resume, call.id)}
        {outcome, measured} = retry(supervisor, context, call, opts)
        {index, {call, outcome, measured}}
      end,
      ordered: false,
      max_concurrency: Keyword.get(opts, :max_concurrency, @max_concurrency),
      timeout: :infinity
    )
  end

  defp finish(%Context{on_call: nil}, _ran), do: :ok
  defp finish(_context, {_call, {:park, _reason}, _measured}), do: :ok

  defp finish(context, {call, outcome, measured}) do
    if annotation(context.tools, call, :read_only, false),
      do: :ok,
      else: context.on_call.({:finished, call.id, outcome, measured})
  end

  defp retry(supervisor, context, call, opts) do
    timeout =
      Keyword.get_lazy(opts, :timeout, fn ->
        annotation(context.tools, call, :timeout, @timeout)
      end)

    attempt = fn -> attempt(supervisor, context, call, timeout) end
    repeatable = repeatable?(Context.tool(context, call))

    case Retry.run(context.retries, attempt,
           transient: &fail(&1, repeatable),
           announce: &retrying(context, call, &1)
         ) do
      {:ok, ran} -> handle_answer(context, call, ran)
      {:spent, ran, _tries} -> handle_answer(context, call, ran)
    end
  end

  defp repeatable?(nil), do: false

  defp repeatable?(tool), do: Tool.repeatable?(tool)

  defp attempt(supervisor, context, call, timeout) do
    task = Task.Supervisor.async_nolink(supervisor, fn -> call(context, call) end)

    case Task.yield(task, timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, ran} -> ran
      {:exit, :killed} -> {:stopped, :killed}
      {:exit, reason} -> {:crashed, {:exit, reason}}
      nil -> {:crashed, {:exit, :timeout}}
    end
  end

  defp fail({:crashed, %UnavailableError{} = error}, _repeatable), do: error
  defp fail({:crashed, reason}, true), do: reason
  defp fail(_ran, _repeatable), do: nil

  defp retrying(context, call, retry) do
    Event.emit(
      context,
      [:wardrik_core, :tool_call, :retrying],
      %{},
      Map.merge(retry, %{
        agent_id: context.agent_id,
        span: context.span,
        call: call
      })
    )
  end

  defp handle_answer(_context, _call, {:crashed, %{__exception__: true} = error}),
    do: {{:error, error}, %{}}

  defp handle_answer(context, call, {:crashed, {:exit, reason}}),
    do: {emit_exit(context, call, reason), %{}}

  defp handle_answer(context, call, {:crashed, reason}),
    do: {emit_exit(context, call, reason), %{}}

  defp handle_answer(context, call, {:stopped, reason}),
    do: {emit_exit(context, call, reason), %{}}

  defp handle_answer(_context, _call, {outcome, measured}), do: {outcome, measured}

  @doc """
  Runs one call from inside a tool through the steps of `run/3`. Returns the
  tool result message the model would be shown, and what the call measured. See
  `WardrikCore.call_tool/2`.
  """
  @spec call_tool(Context.t(), ToolCall.t()) :: {:ok | :error, ReqLLM.Message.t(), map()}
  def call_tool(%Context{} = context, %ToolCall{} = call) do
    inner = %{
      context
      | resume: nil,
        on_call: nil,
        measurements: %{},
        subagent: context.subagent || calling(context)
    }

    [{^call, outcome, measured}] = run_each(inner, [call], [])
    {tag, _output} = settled = settle(outcome, call)
    [message] = messages([{call, settled}], context.tools)
    {tag, message, measured}
  end

  defp calling(%Context{step: {:tool_call, %ToolCall{name: name}}}), do: name
  defp calling(_context), do: "tool"

  defp settle({:park, _reason}, call),
    do: {:error, "#{call.name} waits on a person, so it can't run here. Call it on its own."}

  defp settle(outcome, _call), do: outcome

  @doc """
  The tool result messages for a batch's answered calls, in order, each with its labels.

  Text longer than the tool's `:max_result_bytes` keeps its start and end. A cut answer drops the
  whole copy ReqLLM keeps in the message's metadata, since some providers send that copy in place
  of the text.
  """
  @spec messages([{ToolCall.t(), outcome()}], [Tool.t()]) :: [ReqLLM.Message.t()]
  def messages(results, tools) do
    for {call, {tag, output}} <- results, tag in [:ok, :error] do
      labels = annotation(tools, call, :labels, [])
      limit = annotation(tools, call, :max_result_bytes, @max_result_bytes)
      answer = answer(tag, output)

      call.id
      |> ReqLLM.Context.tool_result(call.name, answer)
      |> label(labels)
      |> cap(limit)
    end
  end

  defp annotation(tools, call, key, default) do
    case Enum.find(tools, &(&1.name == call.name)) do
      nil -> default
      tool -> Tool.annotation(tool, key, default)
    end
  end

  defp cap(message, limit) do
    if count_text_bytes(message) <= limit,
      do: message,
      else: cut(message, limit)
  end

  defp count_text_bytes(message),
    do: Enum.sum(for %{type: :text, text: text} <- message.content, do: byte_size(text))

  defp cut(message, limit) do
    {texts, others} = Enum.split_with(message.content, &(&1.type == :text))
    metadata = Map.delete(message.metadata, ReqLLM.ToolResult.metadata_key())

    part =
      texts
      |> Enum.map_join("\n", & &1.text)
      |> cut_text(limit)
      |> ReqLLM.Message.ContentPart.text()

    %{message | content: [part | others], metadata: metadata}
  end

  defp cut_text(text, limit) do
    size = byte_size(text)
    head = div(limit * 3, 4)
    tail = limit - head

    start =
      text
      |> binary_part(0, head)
      |> String.replace_invalid("")

    ending =
      text
      |> binary_part(size - tail, tail)
      |> String.replace_invalid("")

    start <> cut_note(size, limit) <> ending
  end

  defp cut_note(size, limit) do
    """


    [This result has #{size} bytes. The #{size - limit} bytes in the middle are left out. To see \
    them, call the tool again with narrower arguments, such as a filter, a page or a shorter time \
    range.]

    """
  end

  defp label(message, []), do: message

  defp label(%ReqLLM.Message{metadata: metadata} = message, labels) do
    held = Map.get(metadata, :labels, [])
    %{message | metadata: Map.put(metadata, :labels, Enum.uniq(held ++ labels))}
  end

  defp call(context, tool_call) do
    start(context, tool_call)

    case Context.run(context, {:tool_call, tool_call}, &execute/1) do
      {:ok, %Context{response: outcome, measurements: measured}} -> {outcome, measured}
      {:error, reason} -> {{:error, reason}, %{}}
      {:park, reason, %Context{measurements: measured}} -> {{:park, reason}, measured}
    end
  catch
    :error, reason -> {:crashed, Exception.normalize(:error, reason, __STACKTRACE__)}
    kind, reason -> {:crashed, {kind, reason}}
  end

  defp start(%Context{on_call: nil}, _call), do: :ok
  defp start(%Context{on_call: on_call}, call), do: on_call.({:started, call.id, self()})

  defp emit_exit(context, call, reason) do
    Event.emit(context, [:wardrik_core, :tool_call, :exit], %{
      agent_id: context.agent_id,
      call: call,
      reason: reason
    })

    {:error, {:exit, reason}}
  end

  defp execute(%Context{step: {:tool_call, call}, resume: %Resume{}} = context) do
    context
    |> find_tool(call)
    |> run_tool(call)
  end

  defp execute(%Context{step: {:tool_call, call}} = context), do: run_tool(context, call)

  defp find_tool(context, call) do
    case Context.tool(context, call) do
      nil ->
        context
        |> load_tools()
        |> require_tool(call)

      _tool ->
        context
    end
  end

  defp require_tool(context, call) do
    if Context.tool(context, call) == nil,
      do: raise(UnavailableError, "#{call.name} isn't offered now, so it didn't run."),
      else: context
  end

  defp run_tool(%Context{tools: tools} = context, call) do
    with :run <- InDoubt.check(context, call),
         :run <- Confirmation.check(context, call),
         :run <- Challenge.check(context, call) do
      report_resumed(context, call)
      {:ok, handle_answer(context, Tool.call(tools, call, context))}
    else
      answer -> {:ok, handle_answer(context, answer)}
    end
  end

  defp report_resumed(%Context{on_call: nil}, _call), do: :ok
  defp report_resumed(%Context{resume: nil}, _call), do: :ok

  defp report_resumed(%Context{on_call: on_call} = context, call) do
    repeatable =
      context
      |> Context.tool(call)
      |> repeatable?()

    recovery = if repeatable, do: :repeat, else: :ask
    on_call.({:resumed, call.id, recovery})
  end

  defp handle_answer(_context, {tag, output, %Context{} = context}) when tag in [:ok, :error],
    do: handle_answer(context, {tag, output})

  defp handle_answer(context, answer), do: %{context | response: answer}

  # The model reads an answer as it's kept: as JSON, or as its inspect/1 text where JSON can't hold it.
  defp answer(:ok, [%ReqLLM.Message.ContentPart{} | _parts] = parts), do: parts
  defp answer(:ok, output) when is_binary(output), do: output

  defp answer(:ok, %ReqLLM.ToolResult{output: output} = result),
    do: %{result | output: Term.json_round_trip(output)}

  defp answer(:ok, output) when is_list(output),
    do: %ReqLLM.ToolResult{output: Term.json_round_trip(output)}

  defp answer(:ok, output), do: Term.json_round_trip(output)

  defp answer(:error, %ReqLLM.ToolResult{output: reason} = result),
    do: %{result | output: %{error: message(reason)}}

  defp answer(:error, reason), do: %{error: message(reason)}

  @doc "Returns the error the model is shown for `reason`."
  @spec message(term()) :: String.t()

  def message({:exit, :killed}), do: "The call was stopped before it finished."

  def message({:exit, :timeout}), do: "The call ran out of time, so it was stopped."

  def message(reason), do: Wardrik.Reason.message(reason)
end
