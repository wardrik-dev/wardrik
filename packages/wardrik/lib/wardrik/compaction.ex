defmodule Wardrik.Compaction do
  @moduledoc """
  Keeps a long conversation within the size that a model can read. Before a model call, it
  replaces the older messages with a summary, and keeps the newest messages word for word.

  A model reads the whole conversation again for each answer, and can read only so much. Without
  compaction, a conversation that goes on for weeks costs more with each answer, and in the end
  the model refuses it.

  Every agent has compaction, so you need this page only to change it. An agent's definition sets
  it with `compaction`, such as `compaction: %{at: 0.5, keep: 0.15}`, or turns it off with
  `false`: see [Define agents](definitions.md). To keep facts for longer than a conversation, give
  the agent files: see [Agent files](files.md).

  ## Options

    * `:at` - the share of the context window that starts it. `0.5` unless set.
    * `:keep` - the share kept word for word. `0.15` unless set.
    * `:window` - the window in tokens. Unless set, it's the catalog's window up to `200_000`, or
      `128_000` for a model the catalog doesn't have.
    * `:model` - the model that writes the summary. The agent's own model unless set.
    * `:model_options` - options for the summary's model call, such as `[reasoning_effort: :low]`.
      They merge over the agent's `:model_options`.

  ## Notes

    * A catalog window above 200,000 tokens counts as 200,000. Providers often accept less than
      the catalog says, and a long prompt costs more and answers worse. Set `:window` to use more.
    * It runs before every model call, so a turn with many tool calls is compacted while it runs.
    * It measures the prompt by the tokens the last model call reported, plus an estimate for the
      messages added since that call. Before a turn's first model call, it estimates the history
      alone. A host's middleware may send fewer tools than the agent holds, so only a reported
      count includes them.
    * Compaction is skipped while the history it would summarise is no longer than the part it
      keeps, because a summary would save little. Instructions and tools can't be summarised, so
      an agent with many tools can pass `:at` with a short history. Once the prompt fills 90% of
      the window, compaction runs however short the history is.
    * Policy and budgets apply to the summary's model call.
    * A `:model` with a smaller window than the agent's gets the history in smaller pieces.
    * The summary call sends the agent's instructions, tools and older history unchanged, and
      asks for the summary last. Providers that cache prompts can then reuse the cached start of
      the last call. A different `:model` can't reuse that cache.
    * It cuts the history before a person's message or before a model's answer. A tool call and
      its result always stay together.
    * When the older history is too long for one summary, it is summarised in pieces, in order.
      The summary of each piece builds on the summary of the pieces before it.
    * If none of the kept messages is from a person, the person's latest message is kept word for
      word after the summary. The model still sees what it was asked.
    * The summary keeps the labels of what it replaces, such as `"outside"`.
    * If the provider rejects the prompt as too long, the history is summarised, however short it
      is, and the model is called once more. If that call fails too, the turn gets its error.
    * If a summary fails or comes back empty, the model call runs with the history as it was.
    * Emits `[:wardrik, :conversation, :compacted]`.
  """

  @behaviour Wardrik.Middleware

  alias Wardrik.Context

  @at 0.5
  @keep 0.15
  @window 128_000
  @largest_window 200_000
  @nearly_full 0.9
  @bytes_per_token 4
  @too_long_codes ["context_length_exceeded", "1261"]
  @too_long_phrases ["prompt is too long", "prompt exceeds max length", "maximum context length"]
  @instructions """
  Summarise the conversation so far for yourself, to carry on from in place of it. Keep what was \
  asked and decided, what you did and found, the names, numbers and paths that matter, and what is \
  left to do. Don't call any tools. Write only the summary.\
  """

  @impl Wardrik.Middleware
  def call(%Context{step: :generate} = context, next, opts) do
    settings = read_settings(context, opts)
    compacted = compact(context, settings)

    compacted
    |> next.()
    |> retry_if_too_long(compacted, next, settings)
  end

  def call(context, next, _opts), do: next.(context)

  defp retry_if_too_long({:error, reason} = failed, context, next, settings) do
    if too_long?(reason),
      do: retry_with_summary(failed, context, next, settings),
      else: failed
  end

  defp retry_if_too_long(answered, _context, _next, _settings), do: answered

  defp retry_with_summary(failed, context, next, settings) do
    {older, kept} = split(context.messages, settings.keep)

    case replace_older(context, older, kept, settings) do
      ^context -> failed
      shortened -> next.(shortened)
    end
  end

  defp too_long?(%ReqLLM.Error.API.Request{kind: :context_length_exceeded}), do: true
  defp too_long?(%ReqLLM.Error.API.Request{status: 413}), do: true

  defp too_long?(%ReqLLM.Error.API.Request{provider_code: code})
       when code in @too_long_codes,
       do: true

  defp too_long?(%ReqLLM.Error.API.Request{status: 400, reason: reason}) when is_binary(reason) do
    reason
    |> String.downcase()
    |> String.contains?(@too_long_phrases)
  end

  defp too_long?(_reason), do: false

  defp compact(context, settings) do
    if count_tokens(context) > settings.at,
      do: shorten(context, settings),
      else: context
  end

  defp read_settings(context, opts) do
    window = opts[:window] || find_window(context, context.model)
    summary_window = find_summary_window(context, opts[:model], window)
    at = Keyword.get(opts, :at, @at)
    keep = Keyword.get(opts, :keep, @keep)
    model_options = Keyword.get(opts, :model_options, [])

    %{
      at: at * window,
      keep: keep * window,
      nearly_full: @nearly_full * window,
      piece: at * summary_window,
      model: opts[:model] || context.model,
      model_options: Keyword.merge(context.model_options, model_options)
    }
  end

  defp find_summary_window(_context, nil, window), do: window

  defp find_summary_window(context, model, window) do
    context
    |> find_window(model)
    |> min(window)
  end

  defp find_window(context, model) do
    spec = Context.spec(context, model)

    case WardrikCore.context_window(spec) do
      nil -> @window
      window -> min(window, @largest_window)
    end
  end

  defp shorten(context, settings) do
    {older, kept} = split(context.messages, settings.keep)

    if worth_summarizing?(context, older, settings),
      do: replace_older(context, older, kept, settings),
      else: context
  end

  defp worth_summarizing?(context, older, settings),
    do:
      estimate_tokens(older) > settings.keep or
        count_tokens(context) > settings.nearly_full

  defp replace_older(context, [], _kept, _settings), do: context

  defp replace_older(context, older, kept, settings) do
    case summarize(context, older, settings) do
      {:ok, summarized} ->
        summary = build_summary(summarized.response, older)
        request = pin_request(older, kept)
        replace(context, summarized, [summary | request] ++ kept)

      _failed ->
        context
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

    gain = compute_gain(context.measurements, summarized.measurements)

    Context.add_reported(%{context | messages: messages, private: summarized.private}, gain)
  end

  defp compute_gain(before, measured) do
    Map.new(measured, fn {key, amount} -> {key, amount - Map.get(before, key, 0)} end)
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

  defp summarize(context, older, settings) do
    summarizing = %{
      context
      | response: nil,
        model: settings.model,
        model_options: settings.model_options,
        middleware:
          Enum.reject(context.middleware, &match?({__MODULE__, _opts}, Context.entry(&1)))
    }

    older
    |> split_pieces(settings.piece)
    |> Enum.reduce_while({:ok, summarizing}, &summarize_piece/2)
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

  defp build_summary(response, older) do
    text = ReqLLM.Response.text(response)
    labels = Context.labels(older)

    ReqLLM.Context.user(
      "A summary of the earlier conversation and the work done so far:\n\n" <> text,
      %{labels: labels, notes: Context.read_notes(older)}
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

  defp count_tokens(context), do: estimate_tokens(context.messages)

  defp take_since_answer(messages) do
    messages
    |> Enum.reverse()
    |> Enum.take_while(&(&1.role != :assistant))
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

    notes = for {_name, text} <- message.metadata[:notes] || %{}, do: byte_size(text)

    Enum.sum(text) + Enum.sum(calls) + Enum.sum(notes)
  end
end
