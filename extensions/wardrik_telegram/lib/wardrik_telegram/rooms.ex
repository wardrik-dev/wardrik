defmodule WardrikTelegram.Rooms do
  @moduledoc """
  Binds agents to Telegram groups with `Wardrik.Chat.Rooms`, and shows the binding there.

  A group is bound the first time someone mentions the bot in it. The bot offers the agents that
  person may read:

    * One - it answers there, and the message that mentioned the bot gets its answer. A button
      toggles every message or mentions only. Other buttons switch agents or stop.
    * Several - a button for each, to choose one.
    * None - how to offer one.

  An agent the channel's `:agents` names for the group is bound at once, without an offer.

  A group that becomes a supergroup gets a new ID from Telegram, so it's bound again at the next
  mention.
  """

  alias Wardrik.Chat
  alias Wardrik.Chat.Binding
  alias Wardrik.Chat.Offer
  alias Wardrik.Chat.Workspace
  alias WardrikTelegram.Bot
  alias WardrikTelegram.Keyboard
  alias WardrikTelegram.Payloads
  alias WardrikTelegram.Press
  alias WardrikTelegram.Text

  @most_offers 25

  @doc "Handles a press of a group's button, then shows where things stand."
  @spec answer(Workspace.t(), map(), Bot.t()) :: :ok
  def answer(workspace, %{"data" => "wardrik_room_" <> action} = query, bot) do
    [room: room, id: _id] = Press.locate(query)

    case act(action, workspace, room: room, by: Press.member(query)) do
      {:error, text} -> Press.tell(workspace, query, text)
      shown -> Press.update(workspace, query, message(shown, workspace, bot))
    end
  end

  defp act("agent:" <> key, workspace, opts) do
    with {:ok, %{"g" => agent}} <- Payloads.fetch(workspace, key),
         {:ok, binding, offer} <- Chat.Rooms.chose(workspace, [agent: agent] ++ opts) do
      {:bound, binding, offer}
    else
      _gone -> {:error, "That agent isn't offered here anymore."}
    end
  end

  defp act("answers:" <> answers, workspace, opts) do
    by = opts[:by]

    case Chat.Rooms.answers(workspace, opts[:room], read_answers(answers), by) do
      {:ok, binding} -> {:bound, binding, find_offer(workspace, binding.agent, by)}
      {:error, :not_bound} -> Chat.Rooms.choices(workspace, by)
    end
  end

  defp act("more:stop", workspace, opts) do
    :ok = Chat.Rooms.leave(workspace, opts[:room], opts[:by])
    :stopped
  end

  defp act("more:" <> _choose, workspace, opts), do: Chat.Rooms.choices(workspace, opts[:by])

  defp read_answers("everything"), do: :everything
  defp read_answers(_mentions), do: :mentions

  defp find_offer(workspace, agent, by) do
    workspace
    |> Workspace.list_offered_agents(by)
    |> Enum.find(%Offer{agent: agent}, &(&1.agent == agent))
  end

  @doc "Returns the message that shows a group's binding."
  @spec message(Chat.Rooms.shown() | :stopped, Workspace.t(), Bot.t()) :: map()
  def message({:bound, %Binding{answers: answers}, offer}, _workspace, bot) do
    lines =
      ["👋 <b>#{name_offer(offer)}</b> answers here now."] ++
        describe(offer) ++ [explain_answers(answers, bot)]

    lines
    |> Enum.join("\n")
    |> Keyboard.message([
      [toggle(answers)],
      [
        Keyboard.button("Use another agent", "wardrik_room_more:choose"),
        Keyboard.button("Stop answering here", "wardrik_room_more:stop")
      ]
    ])
  end

  def message({:choose, offers}, workspace, _bot) do
    rows =
      offers
      |> Enum.take(@most_offers)
      |> Enum.map(&[build_choice(workspace, &1)])

    Keyboard.message(
      "Which agent should answer here? It answers when mentioned, and you can change that after.",
      rows
    )
  end

  def message(:none, %Workspace{channel: channel}, _bot),
    do:
      Keyboard.message("No agent answers here yet. " <> Text.escape(channel.offering), [
        [Keyboard.button("Look again", "wardrik_room_more:choose")]
      ])

  def message(:stopped, _workspace, _bot),
    do:
      Keyboard.message("No agent answers here now.", [
        [Keyboard.button("Choose an agent", "wardrik_room_more:choose", :primary)]
      ])

  defp build_choice(workspace, offer) do
    key = Payloads.put(workspace, %{"g" => offer.agent})

    offer
    |> get_display_name()
    |> Keyboard.button("wardrik_room_agent:" <> key)
  end

  defp explain_answers(:everything, %Bot{reads_groups?: true}),
    do: "It answers every message here."

  defp explain_answers(:everything, _bot),
    do:
      "It answers every message that Telegram shows the bot. To show it all of them, make the " <>
        "bot an admin of this group."

  defp explain_answers(:mentions, bot),
    do: "Mention @#{bot.username}, or reply to one of its messages, and it answers."

  defp toggle(:everything),
    do: Keyboard.button("Answer only when mentioned", "wardrik_room_answers:mentions", :primary)

  defp toggle(:mentions),
    do: Keyboard.button("Answer every message", "wardrik_room_answers:everything", :primary)

  defp describe(%Offer{description: description}) when is_binary(description),
    do: ["<i>#{Text.escape(description)}</i>"]

  defp describe(_offer), do: []

  defp get_display_name(%Offer{name: name}) when is_binary(name) and name != "", do: name
  defp get_display_name(%Offer{agent: agent}), do: agent

  defp name_offer(offer) do
    offer
    |> get_display_name()
    |> Text.escape()
  end
end
