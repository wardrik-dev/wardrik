defmodule Wardrik.Compaction do
  @moduledoc """
  Summarises an agent's older history before a model call, so the prompt stays under the
  model's context window. A definition sets it with `compaction`, as `{at: 0.5, keep: 0.15}`, or
  `false` to turn it off.

  ## Options

    * `:at` - the share of the context window that starts it. `0.5` unless set.
    * `:keep` - the share kept word for word. `0.15` unless set.
    * `:window` - the window in tokens, where the catalog has none. `128_000` unless set.

  ## Notes

    * It runs before every model call, so a long turn is compacted while it runs.
    * The size is what the last model call reported, plus an estimate of what came after it.
      Before the first call, it estimates the instructions, the tools and the history.
    * The agent's own model writes the summary. Policy and budgets apply.
    * History is cut before a person's message or before a model's answer, so a tool call is
      never parted from its result.
    * History too long for one summary is summarised in pieces, in order, each carrying on from
      the summary so far.
    * The summary keeps the labels of what it replaces, such as `"outside"`.
    * If a summary fails, the call runs with the history as it was.
    * Emits `[:wardrik, :conversation, :compacted]`.
  """

  @behaviour Wardrik.Middleware

  alias Wardrik.Context

  @at 0.5
  @keep 0.15
  @window 128_000
  @bytes_per_token 4
  @instructions """
  Summarise the conversation so far for yourself, to carry on from in place of it. Keep what was \
  asked and decided, what you did and found, the names, numbers and paths that matter, and what is \
  left to do. Write only the summary.\
  """

  @impl Wardrik.Middleware
  def call(%Context{step: :generate} = context, next, opts) do
    compacted = compact(context, opts)
    next.(compacted)
  end

  def call(context, next, _opts), do: next.(context)

  defp compact(context, opts) do
    spec = Context.spec(context, context.model)
    window = opts[:window] || WardrikCore.context_window(spec) || @window
    at = Keyword.get(opts, :at, @at) * window

    if tokens(context) > at,
      do: handle_summarize(context, Keyword.get(opts, :keep, @keep) * window, at),
      else: context
  end

  defp handle_summarize(context, keep, piece) do
    with {[_ | _] = older, kept} <- split(context.messages, keep),
         {:ok, summarized} <- summarize(context, pieces(older, piece)) do
      replace(context, summarized, [summary(summarized.response, older) | kept])
    else
      _unchanged -> context
    end
  end

  defp split(messages, keep), do: Enum.split(messages, cut(messages, keep))

  defp cut(messages, keep) do
    cuts = cuts(messages)

    case Enum.filter(cuts, fn cut -> estimate(Enum.drop(messages, cut)) <= keep end) do
      [first | _rest] -> first
      [] -> List.last(cuts, 0)
    end
  end

  # Before a person's message or a model's answer, whatever came earlier has all its results.
  defp cuts(messages),
    do:
      for(
        {%{role: role}, index} <- Enum.with_index(messages),
        index > 0 and role in [:user, :assistant],
        do: index
      )

  # Pieces start at cuts too, so none opens with a tool result whose call is in another.
  defp pieces(older, piece) do
    cuts = cuts(older)

    older
    |> Enum.with_index()
    |> Enum.chunk_while([], &segment(&1, &2, cuts), &{:cont, Enum.reverse(&1), []})
    |> Enum.chunk_while([], &fill(&1, &2, piece), &{:cont, &1, []})
  end

  defp segment({message, index}, segment, cuts) do
    if index in cuts,
      do: {:cont, Enum.reverse(segment), [message]},
      else: {:cont, [message | segment]}
  end

  defp fill(segment, [], _piece), do: {:cont, segment}

  defp fill(segment, filled, piece) do
    if estimate(filled ++ segment) > piece,
      do: {:cont, filled, segment},
      else: {:cont, filled ++ segment}
  end

  defp replace(context, summarized, messages) do
    emit(context, messages)

    %{
      context
      | messages: messages,
        private: summarized.private,
        measurements: summarized.measurements
    }
  end

  # The summary is a model call too. It runs without this middleware, so it never compacts.
  defp summarize(context, pieces) do
    summarizing = %{
      context
      | instructions: @instructions,
        tools: [],
        response: nil,
        middleware:
          Enum.reject(context.middleware, &match?({__MODULE__, _opts}, Context.entry(&1)))
    }

    Enum.reduce_while(pieces, {:ok, summarizing}, &summarize_piece/2)
  end

  defp summarize_piece(piece, {:ok, summarizing}) do
    messages = so_far(summarizing.response) ++ piece

    case Context.run(
           %{summarizing | messages: messages},
           {:step, "compaction"},
           &WardrikCore.generate/1
         ) do
      {:ok, summarized} -> {:cont, {:ok, summarized}}
      failed -> {:halt, failed}
    end
  end

  defp so_far(nil), do: []

  defp so_far(response),
    do: [ReqLLM.Context.user("The summary so far:\n\n" <> ReqLLM.Response.text(response))]

  defp summary(response, older) do
    ReqLLM.Context.user(
      "A summary of the conversation before this point:\n\n" <> ReqLLM.Response.text(response),
      %{labels: Context.labels(older)}
    )
  end

  defp emit(context, messages) do
    WardrikCore.Event.emit(context, [:wardrik, :conversation, :compacted], %{}, %{
      agent_id: context.agent_id,
      span: context.span,
      messages_before: length(context.messages),
      messages_after: length(messages),
      tokens_before: tokens(context),
      tokens_after: estimate(messages)
    })
  end

  defp tokens(
         %Context{response: %ReqLLM.Response{usage: %{input_tokens: input} = usage}} = context
       )
       when is_integer(input),
       do: input + Map.get(usage, :output_tokens, 0) + estimate(since_answer(context.messages))

  defp tokens(context) do
    tools = Enum.sum_by(context.tools, &tool_bytes/1)

    div(byte_size(context.instructions || "") + tools, @bytes_per_token) +
      estimate(context.messages)
  end

  defp since_answer(messages) do
    messages
    |> Enum.reverse()
    |> Enum.take_while(&(&1.role != :assistant))
  end

  defp tool_bytes(tool) do
    tool.req_llm
    |> ReqLLM.Tool.to_schema()
    |> JSON.encode!()
    |> byte_size()
  end

  defp estimate(messages), do: div(Enum.sum_by(messages, &bytes/1), @bytes_per_token)

  defp bytes(message) do
    text = for %{text: text} when is_binary(text) <- message.content, do: byte_size(text)

    calls =
      for call <- message.tool_calls || [],
          do: byte_size(call.function.arguments || "") + byte_size(call.function.name)

    Enum.sum(text) + Enum.sum(calls)
  end
end
