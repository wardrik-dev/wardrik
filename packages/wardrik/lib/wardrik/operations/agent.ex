defmodule Wardrik.Operations.Agent do
  @moduledoc false

  alias Wardrik.Credentials.Authorization
  alias Wardrik.Error
  alias Wardrik.EventLog.Cursor
  alias Wardrik.EventLog.Encoder.Value
  alias Wardrik.EventLog.Runs
  alias Wardrik.EventLog.Timeline
  alias Wardrik.JSON
  alias Wardrik.Operations.Changes
  alias Wardrik.Operations.Conversations
  alias Wardrik.Operations.Privacy
  alias Wardrik.Operations.Running
  alias Wardrik.Operations.Snapshot
  alias Wardrik.Tool.Challenge

  @doc "Returns what the agent is doing now."
  @spec read(Wardrik.Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def read(scope, input) do
    {agent, conversation} = key = Running.key(input)

    with :ok <- Snapshot.check_known(scope.wardrik, key) do
      events = Wardrik.events(scope.wardrik)
      activity = Wardrik.EventLog.activity(events, key)
      standing = Snapshot.read_standing(scope.wardrik, key, activity)

      {:ok,
       %{
         "agent" => %{"id" => agent},
         "node" => Snapshot.find_node(scope.wardrik, key),
         "pending" => activity["pending"],
         "next_run" => Snapshot.next_run(scope.wardrik, agent),
         "spent_today" => Wardrik.Spending.today(scope.wardrik, agent),
         "activity" => activity,
         "interrupts" => Snapshot.interrupts(activity),
         "cursor" => Wardrik.EventLog.head(events, [key])
       }
       |> Map.merge(Snapshot.describe(scope.wardrik, agent))
       |> Map.merge(standing)
       |> Snapshot.conversation(conversation)
       |> Privacy.hide_calls(scope, key)}
    end
  end

  @doc """
  Sends the agent a message. Returns its ID and the cursor its answer follows.

  A message the agent already has isn't sent again. The cursor is then the one from before the
  agent got it, so whoever sends it again can still read the answer.

  A message that starts a conversation writes the conversation's record first, so the record
  says who reads the conversation before anyone can read it. A scope whose context has
  `:acts_for` starts a conversation private to that person, such as a report for them. See
  `Wardrik.Operations.Privacy`.

  A message with a `call` names a tool call that the agent makes itself, without its model. See
  `WardrikCore.ask/3` and `Wardrik.Policy.Middleware`.
  """
  @spec ask(Wardrik.Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def ask(scope, input) do
    key = Running.key(input)

    metadata =
      scope
      |> metadata(input["id"] || message_id())
      |> put_action(input)
      |> put_call(input)
      |> put_context(input)
      |> put_caller_metadata(input)
      |> put_actor(scope.actor)
      |> put_private(input)
      |> put_for(scope.context)

    text = text(input)

    with {:ok, pid} <- Running.ensure_awake(scope.wardrik, key),
         :ok <- start_conversation(scope.wardrik, key, {text, metadata}),
         message = %{text: text, metadata: metadata, cursor: head(scope.wardrik, key)},
         {:ok, cursor} <- queue(scope.wardrik, pid, key, message),
         do: {:ok, %{"message" => %{"id" => metadata.id, "cursor" => cursor}}}
  end

  defp head(wardrik, key) do
    wardrik
    |> Wardrik.events()
    |> Wardrik.EventLog.head([key])
  end

  @doc """
  Approves or rejects the calls the agent waits on, all at once.

  An approval of a call that waits on a `Wardrik.Tool.Challenge` gives the phrase in `phrase`. See
  `approve/2`. If one approval lacks it, no decision is applied.

  The audit records who decided each call. It has no note, reason, tool or arguments, because the
  conversation may be private to the people in it.
  """
  @spec decide(Wardrik.Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def decide(scope, %{"decisions" => decisions} = input) do
    key = Running.key(input)

    with :ok <- Snapshot.check_known(scope.wardrik, key),
         {:ok, pid} <- Running.ensure_awake(scope.wardrik, key),
         waiting = read_waiting(pid),
         :ok <- waiting_on(waiting, key, decisions),
         :ok <- check_phrases(waiting, decisions),
         :ok <- resume(pid, decisions, scope) do
      decided = Enum.map(decisions, &handle_decide/1)
      Enum.each(decided, &record_decision(scope, key, &1))
      {:ok, %{"decisions" => decided}}
    end
  end

  defp record_decision(scope, key, %{"id" => id, "decision" => decision}) do
    Changes.record(scope,
      type: "interrupt.decided",
      agent: key,
      data: %{"interrupt" => %{"id" => id}, "decision" => decision}
    )
  end

  @doc """
  Approves one call the agent waits on.

  If the call waits on a `Wardrik.Tool.Challenge`, the input's `phrase` must be the challenge's
  phrase. Otherwise the approval returns `invalid_request` with a message that gives the phrase,
  and the call keeps waiting.
  """
  @spec approve(Wardrik.Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def approve(scope, %{"interrupt" => interrupt} = input) do
    decision =
      input
      |> Map.take(["note", "phrase"])
      |> Map.merge(%{"id" => interrupt, "decision" => "approve"})

    decide(scope, decide_input(input, decision))
  end

  @doc "Rejects one call the agent waits on."
  @spec deny(Wardrik.Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def deny(scope, %{"interrupt" => interrupt} = input) do
    decision = %{"id" => interrupt, "decision" => "reject", "reason" => input["reason"]}
    decide(scope, decide_input(input, decision))
  end

  defp decide_input(input, decision) do
    input
    |> Map.take(["agent", "conversation"])
    |> Map.put("decisions", [decision])
  end

  @doc "Returns the sign-in URL for a call that waits on a person signing in."
  @spec authorization(Wardrik.Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def authorization(scope, %{"interrupt" => interrupt} = input) do
    key = Running.key(input)

    with {:ok, pid} <- Running.ensure_awake(scope.wardrik, key) do
      case sign_in(WardrikCore.get_parked(pid), interrupt) do
        %Authorization{url: url} ->
          {:ok, %{"url" => url}}

        nil ->
          {:error,
           Error.new(:not_found, "#{Running.describe(key)} waits on no sign-in for #{interrupt}.")}
      end
    end
  end

  @doc "Cancels what the agent is doing, and drops its queued messages."
  @spec cancel(Wardrik.Scope.t(), map()) :: {:ok, nil} | {:error, Error.t()}
  def cancel(scope, input) do
    key = Running.key(input)

    with :ok <- Snapshot.check_known(scope.wardrik, key),
         {:ok, pid} <- Running.ensure_awake(scope.wardrik, key) do
      cancel_current(scope, key, pid)
      {:ok, nil}
    end
  end

  @doc "Cancels what the agent `key` is doing. Returns whether there was anything."
  @spec cancel_current(Wardrik.Scope.t(), Running.key(), pid() | nil) :: boolean()
  def cancel_current(_scope, _key, nil), do: false

  def cancel_current(scope, key, pid) do
    case WardrikCore.interrupt(pid) do
      :ok ->
        Changes.record(scope, type: "agent.cancelled", agent: key)
        true

      {:error, :idle} ->
        false
    end
  end

  @doc "Returns a page of the agent's log."
  @spec events(Wardrik.Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def events(scope, input) do
    with {:ok, opts} <- Snapshot.paging(input),
         {:ok, page} <- Snapshot.page(scope, [Running.key(input)], opts) do
      events = Enum.filter(page.events, &Snapshot.typed?(&1, input["types"]))
      {:ok, %{"events" => events, "next" => page.next}}
    end
  end

  @doc "Streams the agent's log as `{event, cursor}`, following new events."
  @spec stream(Wardrik.Scope.t(), map()) :: {:ok, Enumerable.t()} | {:error, Error.t()}
  def stream(scope, input) do
    opts = [after: input["after"], types: input["types"] || :all]

    with {:ok, stream} <- Snapshot.stream(scope, [Running.key(input)], opts),
         do: {:ok, Stream.map(stream, fn {event, cursor} -> {event, Cursor.encode(cursor)} end)}
  end

  @doc """
  Returns the agent's conversation as a timeline for people to read.

  With `"limit"`, it returns that many of the newest items, and `"more"` says whether older items
  remain. With `"before"`, an item ID, it returns the items before that item. With `"through"`, an
  item ID, it returns that item and the items before it, so `"through": "run-1", "limit": 1`
  returns the run alone. With both, it returns the items that both allow.
  """
  @spec timeline(Wardrik.Scope.t(), map()) :: {:ok, map()}
  def timeline(scope, input) do
    events = Wardrik.events(scope.wardrik)
    page = [limit: input["limit"], before: input["before"], through: input["through"]]

    {timeline, cursor} =
      Wardrik.EventLog.view_back(
        events,
        Running.key(input),
        Timeline,
        &Timeline.take_page(&1, page)
      )

    {items, more} = Timeline.page(timeline, page)
    {:ok, %{"items" => JSON.json(items), "more" => more, "cursor" => Cursor.encode(cursor)}}
  end

  @doc """
  Streams the agent's conversation as a timeline, following new events.

  The first element is the newest page, the same page that `timeline/2` answers for the same
  `"limit"`. Each element after it holds, in `"items"`, the items that an event changed, whole.
  Where the conversation was cleared, an element has `"cleared": true` and no items, and the items
  before are gone. Text a model streams comes as `"delta"`, the message's ID and the new text, without
  its run. Streamed reasoning doesn't come at all; the run carries it once the step ends.

  The elements carry no cursor. A stream that starts again starts from a fresh page.
  """
  @spec follow_timeline(Wardrik.Scope.t(), map()) :: {:ok, Enumerable.t()} | {:error, Error.t()}
  def follow_timeline(scope, input) do
    events = Wardrik.events(scope.wardrik)
    key = Running.key(input)
    page = [limit: input["limit"]]

    {timeline, cursor} =
      Wardrik.EventLog.view_back(events, key, Timeline, &Timeline.take_page(&1, page))

    {items, more} = Timeline.page(timeline, page)
    first = {%{"items" => JSON.json(items), "more" => more}, nil}
    after_page = [after: Cursor.encode(cursor), types: :all]

    with {:ok, stream} <- Snapshot.stream(scope, [key], after_page) do
      changes = Stream.transform(stream, timeline, &change_timeline/2)
      {:ok, Stream.concat([first], changes)}
    end
  end

  defp change_timeline({event, _cursor}, timeline) do
    timeline = Timeline.handle_event(event, timeline)
    {describe_change(event, timeline), timeline}
  end

  defp describe_change(
         %{"type" => "wardrik.message.delta", "data" => %{"message" => %{"id" => id}} = data},
         _timeline
       ),
       do: [{%{"delta" => %{"message" => id, "text" => data["delta"]}}, nil}]

  defp describe_change(%{"type" => "wardrik.reasoning.delta"}, _timeline), do: []

  defp describe_change(_event, timeline) do
    timeline
    |> Timeline.list_touched()
    |> describe_touched(timeline)
  end

  defp describe_touched(:reset, _timeline), do: [{%{"items" => [], "cleared" => true}, nil}]
  defp describe_touched([], _timeline), do: []

  defp describe_touched(ids, timeline) do
    items =
      ids
      |> Enum.map(&Timeline.item(timeline, &1))
      |> JSON.json()

    [{%{"items" => items}, nil}]
  end

  @doc """
  Returns the agent's runs in its conversation, newest first, with what each did and cost, and the
  totals across them. With `"all_conversations": true`, it returns the runs of all the agent's
  conversations, and the totals across all of them. Each run names its `"conversation"`, `nil` for
  the agent's own, and the `"triggers"` that started it. With `"trigger"`, a trigger's name, it
  returns only the runs that trigger started, and their totals. The cursor is the agent's
  own conversation's.
  """
  @spec runs(Wardrik.Scope.t(), map()) :: {:ok, map()}
  def runs(scope, input) do
    key = Running.key(input)
    keys = choose_keys(scope.wardrik, key, input["all_conversations"])
    views = Enum.map(keys, &view_runs(scope.wardrik, &1, input["trigger"]))

    each =
      views
      |> Enum.flat_map(&list_runs/1)
      |> Enum.sort_by(& &1.started_at, :desc)

    totals =
      views
      |> Enum.map(fn {_key, runs, _cursor} -> Runs.totals(runs) end)
      |> Runs.sum()

    {_key, _runs, cursor} = List.keyfind(views, key, 0)

    {:ok,
     %{
       "runs" => JSON.json(each),
       "totals" => JSON.json(totals),
       "cursor" => Cursor.encode(cursor)
     }}
  end

  defp choose_keys(wardrik, {agent, nil} = key, true) do
    conversations =
      wardrik
      |> Wardrik.agents()
      |> WardrikCore.list(agent)

    Enum.uniq([key | conversations])
  end

  defp choose_keys(_wardrik, key, _all), do: [key]

  defp view_runs(wardrik, key, trigger) do
    events = Wardrik.events(wardrik)
    {runs, cursor} = Wardrik.EventLog.view(events, key, Runs)
    {key, filter_trigger(runs, trigger), cursor}
  end

  defp filter_trigger(runs, nil), do: runs
  defp filter_trigger(runs, trigger), do: Runs.keep_trigger(runs, trigger)

  defp list_runs({{_agent, conversation}, runs, _cursor}) do
    runs
    |> Runs.runs()
    |> Enum.map(&Map.put(&1, :duration_ms, Runs.duration_ms(&1)))
    |> Enum.map(&Map.put(&1, :conversation, conversation))
  end

  defp queue(wardrik, pid, key, message) do
    case WardrikCore.ask(pid, message.text, message.metadata) do
      :ok -> {:ok, message.cursor}
      {:error, :already_asked} -> {:ok, find_cursor(wardrik, key, message)}
    end
  catch
    :exit, {:timeout, {GenServer, :call, _call}} ->
      why =
        "#{Running.describe(key)} is too busy to confirm the message, but may still answer it."

      {:error, Error.new(:unavailable, why)}

    :exit, {_reason, {GenServer, :call, _call}} ->
      why =
        "#{Running.describe(key)} stopped before it took the message, for example when it moves to another node. Send it again with the same id."

      {:error, Error.new(:unavailable, why)}
  end

  defp find_cursor(wardrik, key, message) do
    events = Wardrik.events(wardrik)

    case Wardrik.EventLog.find_message(events, key, message.metadata.id) do
      {:ok, cursor} -> cursor
      :error -> message.cursor
    end
  end

  defp text(%{"content" => content}), do: content

  defp text(%{"action" => action} = input) do
    clicked = %{"version" => "1.0", "action" => action}

    [
      "The person clicked on the surface #{action["surfaceId"]}, which sent this A2UI action:",
      describe_json(clicked),
      describe_data_model(input)
    ]
    |> List.flatten()
    |> Enum.join("\n\n")
  end

  defp text(%{"call" => %{"tool" => tool} = call}) do
    arguments = Map.get(call, "arguments", %{})
    "Call #{tool} with these arguments:\n\n" <> describe_json(arguments)
  end

  defp text(%{"parts" => parts}),
    do: Enum.map_join(parts, "\n\n", &Map.get(&1, "content", ""))

  defp describe_json(value), do: "```json\n#{Elixir.JSON.encode!(value)}\n```"

  defp describe_data_model(%{"data_model" => data}),
    do: ["The surface's data model:", describe_json(data)]

  defp describe_data_model(_input), do: []

  defp put_action(metadata, %{"action" => action}), do: Map.put(metadata, :action, action)
  defp put_action(metadata, _input), do: metadata

  defp put_call(metadata, %{"call" => %{"tool" => tool} = call}) do
    name = String.replace(tool, "/", "__", global: false)
    Map.put(metadata, :call, %{"name" => name, "arguments" => Map.get(call, "arguments", %{})})
  end

  defp put_call(metadata, _input), do: metadata

  defp put_context(metadata, %{"context" => context}), do: Map.put(metadata, :context, context)
  defp put_context(metadata, _input), do: metadata

  defp put_caller_metadata(metadata, %{"metadata" => caller}),
    do: Map.put(metadata, :metadata, caller)

  defp put_caller_metadata(metadata, _input), do: metadata

  defp put_actor(metadata, nil), do: metadata
  defp put_actor(metadata, actor), do: Map.put(metadata, :actor, actor)

  defp put_private(metadata, %{"private" => true}), do: Map.put(metadata, :private, true)
  defp put_private(metadata, _input), do: metadata

  defp put_for(metadata, %{acts_for: id}), do: Map.put(metadata, :for, id)
  defp put_for(metadata, _context), do: metadata

  defp start_conversation(_wardrik, {_agent, nil}, _message), do: :ok

  defp start_conversation(wardrik, key, {text, metadata}) do
    data =
      %{"message" => %{"role" => "user", "parts" => [%{"type" => "text", "content" => text}]}}
      |> Value.put("action", metadata[:action])
      |> Value.put("sender", Value.principal(metadata.principal))
      |> Value.put("via", Value.encode_actor(metadata[:actor]))
      |> Value.put("private", metadata[:private])
      |> Value.put("for", metadata[:for])

    Conversations.start(wardrik, key, data)
  end

  defp message_id do
    bytes = :crypto.strong_rand_bytes(12)
    "msg_" <> Base.url_encode64(bytes, padding: false)
  end

  defp read_waiting(pid) do
    pid
    |> WardrikCore.get_parked()
    |> waiting()
  end

  defp waiting_on(waiting, key, decisions) do
    case Enum.reject(decisions, &Map.has_key?(waiting, &1["id"])) do
      [] ->
        :ok

      [%{"id" => call} | _rest] ->
        {:error, Error.new(:conflict, "#{Running.describe(key)} doesn't wait on #{call}.")}
    end
  end

  defp waiting(nil), do: %{}

  defp waiting({:tool_calls, results}),
    do: Map.new(for {call, {:park, reason}} <- results, do: {call.id, reason})

  defp waiting(reason), do: %{"model" => reason}

  defp check_phrases(waiting, decisions) do
    decisions
    |> Enum.map(&{&1, waiting[&1["id"]]})
    |> Enum.find_value(:ok, &refuse_mistyped/1)
  end

  defp refuse_mistyped({%{"decision" => "approve"} = decision, %Challenge{phrase: phrase}}),
    do: compare_phrase(decision["phrase"], phrase)

  defp refuse_mistyped(_decision), do: nil

  defp compare_phrase(phrase, phrase), do: nil

  defp compare_phrase(_typed, phrase),
    do: {:error, Error.new(:invalid_request, "Type \"#{phrase}\" to approve this call.")}

  defp resume(pid, decisions, scope) do
    answers = Map.new(decisions, &{&1["id"], answer(&1)})

    case WardrikCore.resume(pid, answers, %{by: scope.principal}) do
      :ok -> :ok
      {:error, :not_parked} -> {:error, Error.new(:conflict, "The agent waits on nothing.")}
    end
  end

  defp answer(%{"decision" => "approve", "note" => note}) when is_binary(note),
    do: {:approve, note}

  defp answer(%{"decision" => "approve"}), do: :approve

  defp answer(%{"decision" => "reject"} = decision),
    do: {:deny, decision["reason"] || "Rejected."}

  defp handle_decide(%{"id" => id, "decision" => "approve"}),
    do: %{"id" => id, "decision" => "approved"}

  defp handle_decide(%{"id" => id, "decision" => "reject"}),
    do: %{"id" => id, "decision" => "rejected"}

  defp sign_in({:tool_calls, parked}, interrupt) do
    Enum.find_value(parked, fn
      {%{id: ^interrupt}, {:park, %Authorization{} = authorization}} -> authorization
      _other -> nil
    end)
  end

  defp sign_in(_parked, _interrupt), do: nil

  defp metadata(%Wardrik.Scope{labels: []} = scope, id), do: %{id: id, principal: scope.principal}

  defp metadata(scope, id),
    do: %{id: id, principal: scope.principal, labels: scope.labels}
end
