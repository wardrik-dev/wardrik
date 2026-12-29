defmodule WardrikTelegram.Answers do
  @moduledoc """
  Handles presses of the buttons `WardrikTelegram.Waiting` posts.

    * Approve and Deny call `Wardrik.Chat.decide/2`, then show who decided under the call, in place
      of the buttons.
    * Telegram has no forms. Approve with a note and Deny with a note ask the person to reply with
      the note, and the reply decides the call. A call that asks for a phrase is approved by a
      reply with the phrase.
    * Only a reply from the person who pressed the button counts.
    * Show link gives only the person who pressed it a Sign in button, and the code for a
      device sign-in. The call goes on once they've signed in.
  """

  alias Wardrik.Chat.Answer
  alias Wardrik.Chat.Member
  alias Wardrik.Chat.Workspace
  alias Wardrik.Error
  alias WardrikTelegram.API
  alias WardrikTelegram.Bot
  alias WardrikTelegram.Keyboard
  alias WardrikTelegram.Payloads
  alias WardrikTelegram.Press
  alias WardrikTelegram.Text
  alias WardrikTelegram.Threads

  @gone "This call isn't waiting anymore."

  @doc "Handles a press of a waiting call's button."
  @spec answer(Workspace.t(), map(), Bot.t()) :: :ok | :ignored
  def answer(workspace, %{"data" => "wardrik_" <> pressed} = query, _bot) do
    case String.split(pressed, ":", parts: 2) do
      [action, key] -> handle_press(workspace, query, action: action, key: key)
      _unknown -> :ignored
    end
  end

  defp handle_press(workspace, query, opts) do
    case Payloads.fetch(workspace, opts[:key]) do
      {:ok, button} -> act(opts[:action], workspace, query, button: button, key: opts[:key])
      :error -> Press.tell(workspace, query, @gone)
    end
  end

  defp act("approve_note", workspace, query, opts),
    do: ask(workspace, query, opts, {"approve", "note", "with a note, to approve the call."})

  defp act("deny_note", workspace, query, opts),
    do: ask(workspace, query, opts, {"deny", "note", "with a note, to deny the call."})

  defp act("approve_phrase", workspace, query, opts) do
    phrase = Text.code(opts[:button]["p"])
    ask(workspace, query, opts, {"approve", "phrase", "with #{phrase} to approve the call."})
  end

  defp act("link", workspace, query, opts) do
    with {:ok, scope} <- Workspace.member_scope(workspace, Press.member(query)),
         {:ok, %Wardrik.Authorization{} = authorization} <-
           Wardrik.Agent.authorization(scope, describe_call(opts[:button])) do
      Press.show(workspace, query, sign_in(authorization))
    else
      {:error, %Error{message: message}} -> Press.tell(workspace, query, message)
      {:error, why} -> Press.tell(workspace, query, why)
    end
  end

  defp act(action, workspace, query, opts) when action in ["approve", "deny"] do
    member = Press.member(query)
    answer = build_answer(opts[:button], member, decide(action, nil))

    case Wardrik.Chat.decide(workspace, answer) do
      {:ok, _decision} ->
        :ok = Payloads.delete(workspace, opts[:key])
        Press.update(workspace, query, show_decided(opts[:button], answer))

      {:error, message} ->
        Press.tell(workspace, query, message)
    end
  end

  defp act(_action, _workspace, _query, _opts), do: :ignored

  defp ask(workspace, query, opts, {action, wanted, how}) do
    :ok = Press.acknowledge(workspace, query)
    member = Press.member(query)
    [room: room, id: call] = Press.locate(query)

    message = %{
      chat_id: room,
      text: "#{Press.mention(member)}, reply to this message #{how}",
      parse_mode: "HTML",
      reply_parameters: Threads.reply(call),
      reply_markup: %{force_reply: true, selective: true}
    }

    with {:ok, %{"message_id" => id}} <- API.request_in(workspace, "sendMessage", message) do
      Payloads.put(workspace, build_question_key(room, id), %{
        "k" => opts[:key],
        "a" => action,
        "w" => wanted,
        "u" => member.id,
        "m" => call
      })
    end

    :ok
  end

  defp build_question_key(room, id), do: "questions/#{room}/#{id}"

  @doc """
  Decides a call with `message`, when it replies to the bot's question for a note or a phrase.
  Returns `:none` when it replies to no such question.
  """
  @spec take_reply(Workspace.t(), map()) :: :ok | :none
  def take_reply(
        workspace,
        %{"reply_to_message" => %{"message_id" => question}, "text" => text} = message
      ) do
    %{"chat" => %{"id" => room}} = message
    key = build_question_key(room, question)
    member = Press.member(message)

    case Payloads.fetch(workspace, key) do
      {:ok, %{"u" => asked} = kept} when asked == member.id ->
        place = [room: to_string(room), question: to_string(question), key: key]
        decide_kept(workspace, kept, {member, String.trim(text)}, place)

      {:ok, _asked_another} ->
        :ok

      :error ->
        :none
    end
  end

  def take_reply(_workspace, _message), do: :none

  defp decide_kept(workspace, kept, {member, text}, place) do
    case Payloads.fetch(workspace, kept["k"]) do
      {:ok, button} -> decide_replied(workspace, {kept, button}, {member, text}, place)
      :error -> say(workspace, @gone, place)
    end
  end

  defp decide_replied(workspace, {kept, button}, {member, text}, place) do
    answer = fill_answer(kept, button, member, text)

    case Wardrik.Chat.decide(workspace, answer) do
      {:ok, _decision} ->
        :ok = Payloads.delete(workspace, kept["k"])
        :ok = Payloads.delete(workspace, place[:key])
        :ok = API.delete_message(workspace, place[:room], place[:question])
        shown = show_decided(button, answer)
        _edited = API.edit_message(workspace, shown, room: place[:room], id: kept["m"])
        :ok

      {:error, why} ->
        say(workspace, why, place)
    end
  end

  defp fill_answer(%{"w" => "phrase", "a" => action}, button, member, text) do
    answer = build_answer(button, member, decide(action, nil))
    %{answer | phrase: text}
  end

  defp fill_answer(%{"w" => "note", "a" => action}, button, member, text),
    do: build_answer(button, member, decide(action, text))

  defp say(workspace, why, place) do
    message = %{chat_id: place[:room], text: "⚠️ " <> why}
    _said = API.request_in(workspace, "sendMessage", message)
    :ok
  end

  defp build_answer(button, %Member{} = member, decision),
    do: %Answer{
      member: member,
      agent: button["g"],
      conversation: button["c"],
      interrupt: button["i"],
      asked_by: button["a"],
      decision: decision
    }

  defp decide("approve", note), do: {:approve, note}
  defp decide("deny", note), do: {:deny, note}

  defp describe_call(%{"c" => conversation} = button) when is_binary(conversation),
    do: [agent: button["g"], interrupt: button["i"], conversation: conversation]

  defp describe_call(button), do: [agent: button["g"], interrupt: button["i"]]

  defp show_decided(button, %Answer{member: member, decision: {decided, note}}) do
    verb = if decided == :approve, do: "Approved", else: "Denied"
    line = "<i>#{verb} by #{Press.mention(member)}#{describe_note(note)}</i>"
    Keyboard.message(button["t"] <> "\n\n" <> line, [])
  end

  defp describe_note(nil), do: ""

  defp describe_note(note) do
    clipped =
      note
      |> Text.clip(500)
      |> Text.escape()

    ": " <> clipped
  end

  defp sign_in(%Wardrik.Authorization{url: url, code: code}) do
    button = Keyboard.link("Sign in", url)

    code
    |> describe_sign_in()
    |> Keyboard.message([[button]])
  end

  defp describe_sign_in(nil),
    do: "Sign in, and the call goes on once you're done. Only you see this."

  defp describe_sign_in(code),
    do:
      "Sign in with the code #{Text.code(code)}, and the call goes on once you're done. Only you see this."
end
