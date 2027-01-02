defmodule WardrikCore.Turn do
  @moduledoc false
  alias Wardrik.Context
  alias Wardrik.Reason
  alias Wardrik.Resume
  alias Wardrik.Tool.Name
  alias Wardrik.ToolGroups
  alias WardrikCore.Event
  alias WardrikCore.InDoubt
  alias WardrikCore.Notes
  alias WardrikCore.Reasoning
  alias WardrikCore.Retry
  alias WardrikCore.ToolRunner
  alias WardrikCore.Usage

  @type checkpoint :: %{
          messages: [ReqLLM.Message.t()],
          calls: [Wardrik.ToolCall.t()],
          results: %{optional(String.t()) => ToolRunner.outcome()},
          rounds: non_neg_integer() | :infinity,
          metadata: map(),
          private: map(),
          span: WardrikCore.Span.t(),
          measurements: map()
        }

  @spec run(Context.t()) :: Wardrik.Middleware.result()
  def run(%Context{} = context) do
    context
    |> Context.load_tools()
    |> Context.run(:turn, fn context -> loop(context, context.max_rounds) end)
  end

  @doc """
  Re-enters a turn where it parked.
  """
  @spec resume(Context.t(), Resume.t()) :: Wardrik.Middleware.result()
  def resume(%Context{} = context, %Resume{} = resume) do
    loaded = Context.load_tools(context)
    context = %{loaded | resume: resume}
    Context.run(context, :turn, fn context -> reenter(context, resume) end)
  end

  @doc """
  Carries on a lost turn from the checkpoint it saved, under the same span. The context holds the
  turn's messages that the checkpoint saved.

  1. If the turn was lost before it ran any calls, it starts again from its first step.
  2. If the turn was lost while its tools ran, a call whose result was saved isn't run again. Its
     saved result is used, and the `[:tool_call, :replayed]` event says so. Any other call may already
     have run. A call whose tool is safe to repeat, `read_only` or `idempotent`, is repeated. The
     rest park as `:in_doubt`. A call that was saved as waiting on a person waits again.
     A call whose tool isn't offered yet, such as a worker's before the worker connects again, is
     tried again as the agent's `:retries` allow.
  """
  @spec recover(Context.t(), map()) :: Wardrik.Middleware.result()
  def recover(%Context{} = context, %{calls: [], rounds: rounds} = checkpoint) do
    context
    |> restore(checkpoint)
    |> Context.run(:turn, fn context -> loop(context, rounds) end)
  end

  def recover(%Context{} = context, %{calls: calls, results: saved, rounds: rounds} = checkpoint) do
    {finished, unfinished} = Enum.split_with(calls, &is_map_key(saved, &1.id))

    context
    |> restore(checkpoint)
    |> Context.run(:turn, fn context ->
      Enum.each(finished, &announce_replayed(context, &1, saved[&1.id]))
      resume = InDoubt.resumes(unfinished)
      {ran, context} = ToolRunner.run(context, unfinished, resume: resume)
      results = Enum.map(calls, fn call -> {call, saved[call.id]} end)
      continue(context, replace_outcomes(results, ran), rounds)
    end)
  end

  defp announce_replayed(_context, _call, {:park, _reason}), do: :ok

  defp announce_replayed(context, call, outcome) do
    Event.emit(context, [:wardrik_core, :tool_call, :replayed], %{}, %{
      agent_id: context.agent_id,
      span: context.span,
      call: call,
      response: outcome
    })
  end

  @doc """
  Returns the checkpoint of a turn about to run `calls` with `rounds` left. A turn that starts saves
  one with no calls, so that a restart carries it on under the same span from its first step.
  """
  @spec checkpoint(Context.t(), [Wardrik.ToolCall.t()], non_neg_integer() | :infinity) ::
          checkpoint()
  def checkpoint(%Context{} = context, calls, rounds),
    do: %{
      messages: context.messages,
      calls: calls,
      results: %{},
      rounds: rounds,
      metadata: context.metadata,
      private: context.private,
      span: context.span,
      measurements: context.measurements
    }

  defp restore(context, checkpoint) do
    loaded = Context.load_tools(context)

    %{
      loaded
      | metadata: Map.merge(context.metadata, checkpoint.metadata),
        private: checkpoint.private,
        span: checkpoint.span,
        measurements: checkpoint.measurements
    }
  end

  @doc "Calls the context's model once in a `:generate` step and streams nothing."
  @spec call_model(Context.t()) :: Wardrik.Middleware.result()
  def call_model(%Context{} = context),
    do: Context.run(context, :generate, &call(&1, fn _chunk -> :ok end))

  @doc "Asks the turn running in `pid` to end at its next step."
  @spec yield(pid()) :: :ok
  def yield(pid) do
    send(pid, {__MODULE__, :yield})
    :ok
  end

  defp reenter(context, %Resume{reason: {:tool_calls, results}} = resume) do
    context = clear_resume(context)
    parked = collect_parked_calls(results)
    calls = Enum.map(parked, fn {call, _reason} -> call end)
    {rerun, context} = ToolRunner.run(context, calls, resume: resume_each(parked, resume))

    rerun = Enum.map(rerun, &refuse_denied(&1, resume.input))
    continue(context, replace_outcomes(results, rerun), context.max_rounds)
  end

  defp reenter(context, _resume), do: loop(context, context.max_rounds)

  # A call a person rejected is refused, even if what it waited on, such as a sign-in, would
  # have it wait again.
  defp refuse_denied({call, {:park, _reason}} = result, input) when is_map(input) do
    case Map.get(input, call.id) do
      {:deny, reason} -> {call, {:error, reason}}
      _answer -> result
    end
  end

  defp refuse_denied(result, _input), do: result

  defp collect_parked_calls(results) do
    for {call, {:park, reason}} <- results, do: {call, reason}
  end

  defp resume_each(parked, resume) do
    Map.new(parked, fn {call, reason} -> {call.id, %{resume | reason: reason}} end)
  end

  defp replace_outcomes(results, rerun) do
    rerun_outcomes = Map.new(rerun, fn {call, outcome} -> {call.id, outcome} end)

    Enum.map(results, fn {call, outcome} ->
      {call, Map.get(rerun_outcomes, call.id, outcome)}
    end)
  end

  defp loop(_context, 0), do: {:error, :max_rounds}

  defp loop(context, rounds) do
    if yield_requested?(), do: {:ok, context}, else: step(context, rounds)
  end

  defp step(context, rounds) do
    case Context.direct_call(context) do
      nil -> generate_step(context, rounds)
      call -> call_directly(context, call, rounds)
    end
  end

  defp call_directly(context, call, rounds) do
    message = ReqLLM.Context.assistant("", tool_calls: [{call.name, call.arguments, id: call.id}])

    context
    |> append_messages([message])
    |> run_tools([call], rounds)
  end

  defp generate_step(context, rounds) do
    with {:ok, context} <- handle_generate(context) do
      context = clear_resume(context)

      case tool_calls(context.response) do
        [] -> {:ok, context}
        calls -> run_tools(context, calls, rounds)
      end
    end
  end

  defp handle_generate(
         %Context{resume: %Resume{reason: %Retry.Exhausted{}, input: input}} = context
       )
       when is_map(input) do
    case Map.get(input, "model") do
      {:deny, reason} -> {:error, reason}
      _try_again -> retry(context)
    end
  end

  defp handle_generate(context), do: retry(context)

  defp retry(context) do
    generate = fn -> Context.run(context, :generate, &generate/1) end

    case Retry.run(context.retries, generate,
           transient: &model_failure/1,
           announce: &model_retrying(context, &1)
         ) do
      {:ok, generated} -> generated
      {:spent, failed, tries} -> spend(context, failed, tries)
    end
  end

  defp model_failure({:error, reason}), do: if(Retry.transient?(reason), do: reason)
  defp model_failure(_generated), do: nil

  defp model_retrying(context, retry) do
    Event.emit(
      context,
      [:wardrik_core, :message, :retrying],
      %{},
      Map.merge(retry, %{agent_id: context.agent_id, span: context.span})
    )
  end

  defp spend(context, {:error, reason} = failed, tries) do
    case Retry.on_exhausted(context.retries) do
      :fail ->
        failed

      :ask ->
        message = "The model failed #{times(tries)}: #{Reason.message(reason)}. Try again?"
        {:park, %Retry.Exhausted{message: message, labels: Context.labels(context)}, context}
    end
  end

  defp times(1), do: "once"
  defp times(tries), do: "#{tries} times"

  defp tool_calls(response) do
    response
    |> ReqLLM.Response.tool_calls()
    |> Enum.map(&Wardrik.ToolCall.from_req_llm/1)
  end

  defp run_tools(context, calls, rounds) do
    checkpoint = checkpoint(context, calls, rounds)
    :ok = save_checkpoint(context, checkpoint)
    {results, context} = ToolRunner.run(context, calls)
    continue(context, results, rounds)
  end

  defp save_checkpoint(%Context{checkpoint: nil}, _checkpoint), do: :ok
  defp save_checkpoint(%Context{checkpoint: save}, checkpoint), do: save.(checkpoint)

  defp continue(context, results, rounds) do
    if any_parked?(results),
      do: {:park, {:tool_calls, results}, context},
      else: carry_on(context, results, rounds)
  end

  defp carry_on(context, results, rounds) do
    loaded = Context.load_tools(context)
    messages = ToolRunner.messages(results, context.tools ++ loaded.tools)
    answered = append_messages(loaded, messages)

    case Context.direct_call(answered) do
      nil -> loop(answered, less(rounds))
      _call -> {:ok, answered}
    end
  end

  defp less(:infinity), do: :infinity
  defp less(rounds), do: rounds - 1

  defp yield_requested? do
    receive do
      {__MODULE__, :yield} -> true
    after
      0 -> false
    end
  end

  defp any_parked?(results) do
    Enum.any?(results, fn {_call, outcome} -> match?({:park, _reason}, outcome) end)
  end

  defp clear_resume(context), do: %{context | resume: nil}

  defp append_messages(context, messages),
    do: %{context | messages: context.messages ++ messages}

  defp dispatch(%Context{on_chunk: handlers} = context, chunk) do
    stream(context, chunk)
    Enum.each(handlers, fn handler -> handler.(chunk) end)
  end

  defp stream(context, %ReqLLM.StreamChunk{type: type, text: text})
       when type in [:content, :thinking] do
    Event.emit(context, [:wardrik_core, :message, :delta], %{}, %{
      agent_id: context.agent_id,
      span: context.span,
      kind: type,
      text: text
    })
  end

  defp stream(_context, _chunk), do: :ok

  defp prompt(%Context{instructions: nil, messages: messages}),
    do: Enum.map(messages, &describe/1)

  defp prompt(%Context{instructions: instructions, messages: messages}),
    do: [ReqLLM.Context.system(instructions) | Enum.map(messages, &describe/1)]

  defp describe(%ReqLLM.Message{role: :user, metadata: metadata} = message) do
    about =
      [describe_context(metadata[:context]), describe_sent(metadata[:sent_at])]
      |> Enum.reject(&is_nil/1)
      |> Enum.map(&ReqLLM.Message.ContentPart.text/1)

    %{message | content: message.content ++ about ++ Notes.describe(message)}
  end

  defp describe(message), do: message

  defp describe_context(context) when is_binary(context),
    do: "(From the app the person writes in, not from the person: #{context})"

  defp describe_context(_context), do: nil

  # The model knows the time only from each message's, so it can work out "tomorrow at 9".
  defp describe_sent(%DateTime{} = sent), do: "(Sent #{format_sent_line(sent)}.)"
  defp describe_sent(_sent), do: nil

  defp format_sent_line(sent), do: Calendar.strftime(sent, "%A %Y-%m-%d %H:%M UTC")

  defp generate(%Context{} = context), do: call(context, &dispatch(context, &1))

  defp call(context, on_chunk) do
    tools =
      context
      |> ToolGroups.list_sent()
      |> Enum.map(& &1.req_llm)

    opts = [tools: tools] ++ Context.model_options(context, context.model)
    spec = Context.spec(context, context.model)

    with {:ok, streamed} <- ReqLLM.stream_text(spec, names_for_model(prompt(context)), opts),
         {:ok, response} <- ReqLLM.StreamResponse.process_stream(streamed, on_chunk: on_chunk) do
      response =
        response
        |> Usage.count_prompt()
        |> names_from_model(context.tools)
        |> join_reasoning()

      context =
        Context.measure(
          %{context | response: response},
          Usage.measurements(response, spec, context.prices)
        )

      {:ok, append_messages(context, [response.message])}
    else
      {:error, reason} -> {:error, unwrap_rejection(reason)}
    end
  end

  defp join_reasoning(response), do: %{response | message: Reasoning.join(response.message)}

  defp unwrap_rejection(%ReqLLM.Error.API.Stream{cause: cause} = broken) do
    case unwrap_rejection(cause) do
      %ReqLLM.Error.API.Request{} = rejected -> rejected
      _broke -> broken
    end
  end

  defp unwrap_rejection(reason), do: reason

  defp names_for_model(messages), do: Enum.map(messages, &message_names_for_model/1)

  defp message_names_for_model(%ReqLLM.Message{role: :tool, name: name} = message)
       when is_binary(name),
       do: %{message | name: Name.for_model(name)}

  defp message_names_for_model(%ReqLLM.Message{tool_calls: [_ | _] = calls} = message),
    do: %{
      message
      | tool_calls: Enum.map(calls, &rename_call(&1, Name.for_model(ReqLLM.ToolCall.name(&1))))
    }

  defp message_names_for_model(message), do: message

  defp names_from_model(
         %ReqLLM.Response{message: %ReqLLM.Message{tool_calls: [_ | _]}} = response,
         tools
       ) do
    names = Map.new(tools, &{Name.for_model(&1.name), &1.name})

    calls =
      Enum.map(response.message.tool_calls, fn call ->
        sent = ReqLLM.ToolCall.name(call)
        rename_call(call, Map.get(names, sent, sent))
      end)

    put_in(response.message.tool_calls, calls)
  end

  defp names_from_model(response, _tools), do: response

  defp rename_call(%ReqLLM.ToolCall{function: function} = call, name),
    do: %{call | function: Map.put(function, :name, name)}
end
