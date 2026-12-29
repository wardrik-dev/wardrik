defmodule WardrikTelegram.NextSteps do
  @moduledoc """
  Shows questions as buttons, for a member to ask with a press: the ones a run suggested, under its
  reply, and the ones that the bot suggests when someone starts a chat with it. See
  `Wardrik.Chat.Prompts`.

  When a member presses one, the chat gets a message saying what they asked, and the agent gets the
  question as if they had typed it. The question buttons then go away.
  """

  alias Wardrik.Chat.Inbound
  alias Wardrik.Chat.Workspace
  alias WardrikTelegram.API
  alias WardrikTelegram.Bot
  alias WardrikTelegram.Keyboard
  alias WardrikTelegram.Payloads
  alias WardrikTelegram.Press
  alias WardrikTelegram.Text
  alias WardrikTelegram.Threads

  @shown 5
  @action "wardrik_prompt:"

  @doc "Returns a row for each of `prompts`, at most five, to ask in `:thread` of `:room`."
  @spec rows(Workspace.t(), [String.t()], room: String.t(), thread: String.t()) ::
          [[Keyboard.button()]]
  def rows(workspace, prompts, opts) do
    prompts
    |> Enum.take(@shown)
    |> Enum.map(&[build_button(workspace, &1, opts)])
  end

  defp build_button(workspace, prompt, opts) do
    key = Payloads.put(workspace, %{"q" => prompt, "r" => opts[:room], "t" => opts[:thread]})
    Keyboard.button(prompt, @action <> key)
  end

  @doc "Handles a press of one of the question buttons."
  @spec answer(Workspace.t(), map(), Bot.t()) :: :ok
  def answer(workspace, %{"data" => @action <> key} = query, _bot) do
    case Payloads.fetch(workspace, key) do
      {:ok, button} -> ask(workspace, query, button)
      :error -> Press.tell(workspace, query, "That question isn't offered anymore.")
    end
  end

  defp ask(workspace, query, %{"q" => prompt, "r" => room, "t" => thread}) do
    :ok = Press.acknowledge(workspace, query)
    :ok = drop_prompts(workspace, query)
    member = Press.member(query)
    place = [room: room, thread: thread]
    said = "#{Press.mention(member)} asked: #{Text.escape(prompt)}"

    with {:ok, id} <- Threads.post(workspace, Keyboard.message(said, []), place) do
      inbound = %Inbound{
        room: room,
        thread: thread,
        id: id,
        sender: member,
        text: prompt,
        mentioned?: true,
        direct?: room == member.id
      }

      workspace
      |> Wardrik.Chat.answer_inbound(inbound)
      |> tell_refusal(workspace, place)
    end

    :ok
  end

  defp drop_prompts(workspace, %{"message" => message} = query) do
    [room: room, id: id] = Press.locate(query)
    rows = get_in(message, ["reply_markup", "inline_keyboard"]) || []
    kept = Enum.reject(rows, &asks?/1)

    params = %{
      chat_id: room,
      message_id: String.to_integer(id),
      reply_markup: Keyboard.markup(kept)
    }

    _dropped = API.request_in(workspace, "editMessageReplyMarkup", params)
    :ok
  end

  defp asks?(row), do: Enum.any?(row, &String.starts_with?(&1["callback_data"] || "", @action))

  defp tell_refusal({:error, why}, workspace, place),
    do: Threads.post(workspace, Keyboard.message("⚠️ " <> Text.escape(why), []), place)

  defp tell_refusal(_asked, _workspace, _place), do: :ok
end
