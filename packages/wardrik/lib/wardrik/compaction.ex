defmodule Wardrik.Compaction do
  @moduledoc """
  Summarises an agent's older history before a model call, so the prompt stays under the
  model's context window. A definition sets it with `compaction`, as `{at: 0.5, keep: 0.15}`, or
  `false` to turn it off.

  ## Options

    * `:at` - the share of the context window that starts it. `0.5` unless set.
    * `:keep` - the share kept word for word. `0.15` unless set.
    * `:window` - the window in tokens. Unless set, it's the catalog's window up to `200_000`, or
      `128_000` for a model the catalog doesn't have.

  ## Notes

    * A catalog window above 200,000 tokens counts as 200,000. Providers often accept less than
      the catalog says, and a long prompt costs more and answers worse. Set `:window` to use more.
    * It runs before every model call, so a turn with many tool calls is compacted while it runs.
    * It measures the prompt by the tokens the last model call reported, plus an estimate for the
      messages added since that call. Before the agent's first model call, it estimates the
      instructions, the tool definitions and the history.
    * The agent's own model writes the summary. Policy and budgets apply.
    * The summary call sends the agent's instructions, tools and older history unchanged, and
      asks for the summary last. Providers that cache prompts can then reuse the cached start of
      the last call.
    * It cuts the history before a person's message or before a model's answer. A tool call and
      its result always stay together.
    * When the older history is too long for one summary, it is summarised in pieces, in order.
      The summary of each piece builds on the summary of the pieces before it.
    * If none of the kept messages is from a person, the person's latest message is kept word for
      word after the summary. The model still sees what it was asked.
    * The summary keeps the labels of what it replaces, such as `"outside"`.
    * If a summary fails or comes back empty, the model call runs with the history as it was.
    * Emits `[:wardrik, :conversation, :compacted]`.
  """

  @behaviour Wardrik.Middleware

  alias Wardrik.Context

  @at 0.5
  @keep 0.15
  @window 128_000
  @largest_window 200_000
  @bytes_per_token 4
  @instructions """
  Summarise the conversation so far for yourself, to carry on from in place of it. Keep what was \
  asked and decided, what you did and found, the names, numbers and paths that matter, and what is \
  left to do. Don't call any tools. Write only the summary.\
  """

  @impl Wardrik.Middleware
  def call(%Context{step: :generate} = context, next, opts) do
    compacted = compact(context, opts)
    next.(compacted)
  end

  def call(context, next, _opts), do: next.(context)

  defp compact(context, opts) do
    spec = Context.spec(context, context.model)
    window = opts[:window] || find_window(spec)
    at = Keyword.get(opts, :at, @at) * window

    if count_tokens(context) > at,
      do: handle_summarize(context, Keyword.get(opts, :keep, @keep) * window, at),
      else: context
  end

  defp find_window(spec) do
    case WardrikCore.context_window(spec) do
      nil -> @window
      window -> min(window, @largest_window)
    end
  end

  defp handle_summarize(context, keep, piece) do
    with {[_ | _] = older, kept} <- split(context.messages, keep),
         pieces = split_pieces(older, piece),
         {:ok, summarized} <- summarize(context, pieces) do
      summary = summary(summarized.response, older)
      request = pin_request(older, kept)
      replace(context, summarized, [summary | request] ++ kept)
    else
      _unchanged -> context
    end
  end

  defp split(messages, keep) do
    cut = find_cut(messages, keep)
    Enum.split(messages, cut)
  end

  defp find_cut(messages, keep) do
    cuts = find_cuts(messages)

    case Enum.filter(cuts, &(estimate_tail(messages, &1) <= keep)) do
      [first | _rest] -> first
      [] -> List.last(cuts, 0)
    end
  end

  defp estimate_tail(messages, cut) do
    messages
    |> Enum.drop(cut)
    |> estimate_tokens()
  end

  defp find_cuts(messages),
    do:
      for(
        {%{role: role}, index} <- Enum.with_index(messages),
        index > 0 and role in [:user, :assistant],
        do: index
      )

  defp split_pieces(older, piece) do
    cuts = find_cuts(older)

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
    if estimate_tokens(filled ++ segment) > piece,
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

  defp pin_request(older, kept) do
    if Enum.any?(kept, &(&1.role == :user)),
      do: [],
      else: take_last_request(older)
  end

  defp take_last_request(older) do
    older
    |> Enum.filter(&(&1.role == :user))
    |> Enum.take(-1)
  end

  defp summarize(context, pieces) do
    summarizing = %{
      context
      | response: nil,
        middleware:
          Enum.reject(context.middleware, &match?({__MODULE__, _opts}, Context.entry(&1)))
    }

    Enum.reduce_while(pieces, {:ok, summarizing}, &summarize_piece/2)
  end

  defp summarize_piece(piece, {:ok, summarizing}) do
    carried = carry_summary(summarizing.response)
    ask = ReqLLM.Context.user(@instructions)
    asking = %{summarizing | messages: carried ++ piece ++ [ask]}

    case Context.run(asking, {:step, "compaction"}, &WardrikCore.generate/1) do
      {:ok, summarized} -> check_summary(summarized)
      failed -> {:halt, failed}
    end
  end

  defp check_summary(summarized) do
    if ReqLLM.Response.text(summarized.response) == "",
      do: {:halt, {:error, :no_summary}},
      else: {:cont, {:ok, summarized}}
  end

  defp carry_summary(nil), do: []

  defp carry_summary(response) do
    text = ReqLLM.Response.text(response)
    [ReqLLM.Context.user("The summary of the conversation so far:\n\n" <> text)]
  end

  defp summary(response, older) do
    text = ReqLLM.Response.text(response)
    labels = Context.labels(older)

    ReqLLM.Context.user(
      "A summary of the earlier conversation and the work done so far:\n\n" <> text,
      %{labels: labels}
    )
  end

  defp emit(context, messages) do
    WardrikCore.Event.emit(context, [:wardrik, :conversation, :compacted], %{}, %{
      agent_id: context.agent_id,
      span: context.span,
      messages_before: length(context.messages),
      messages_after: length(messages),
      tokens_before: count_tokens(context),
      tokens_after: estimate_tokens(messages)
    })
  end

  defp count_tokens(
         %Context{response: %ReqLLM.Response{usage: %{input_tokens: input} = usage}} = context
       )
       when is_integer(input) do
    added = take_since_answer(context.messages)
    input + Map.get(usage, :output_tokens, 0) + estimate_tokens(added)
  end

  defp count_tokens(context) do
    tools = Enum.sum_by(context.tools, &measure_tool/1)
    instructions = byte_size(context.instructions || "")
    div(instructions + tools, @bytes_per_token) + estimate_tokens(context.messages)
  end

  defp take_since_answer(messages) do
    messages
    |> Enum.reverse()
    |> Enum.take_while(&(&1.role != :assistant))
  end

  defp measure_tool(tool) do
    tool.req_llm
    |> ReqLLM.Tool.to_schema()
    |> JSON.encode!()
    |> byte_size()
  end

  defp estimate_tokens(messages) do
    messages
    |> Enum.sum_by(&bytes/1)
    |> div(@bytes_per_token)
  end

  defp bytes(message) do
    text = for %{text: text} when is_binary(text) <- message.content, do: byte_size(text)

    calls =
      for call <- message.tool_calls || [],
          do: byte_size(call.function.arguments || "") + byte_size(call.function.name)

    Enum.sum(text) + Enum.sum(calls)
  end
end
