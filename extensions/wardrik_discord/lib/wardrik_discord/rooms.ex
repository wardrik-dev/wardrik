defmodule WardrikDiscord.Rooms do
  @moduledoc """
  Binds agents to Discord channels with `Wardrik.Chat.Rooms`, and shows the binding there.

  A bot joins a whole server, not one channel, so a channel is bound the first time someone
  mentions the bot in it. The bot offers the agents that person may read:

    * One - it answers there, and the message that mentioned the bot gets its answer. A button
      toggles every message or mentions only. Other buttons switch agents or stop.
    * Several - a menu to choose one from.
    * None - how to offer one.

  An agent the channel's `:agents` names for the room is bound at once, without an offer.
  """

  alias Wardrik.Chat
  alias Wardrik.Chat.Binding
  alias Wardrik.Chat.Offer
  alias Wardrik.Chat.Workspace
  alias WardrikDiscord.Components
  alias WardrikDiscord.Interaction
  alias WardrikDiscord.Text

  @approving "A call that needs approval waits in its thread for someone who may decide it."

  @doc "Handles a press of a room's button, or a choice from its menu, then shows where things stand."
  @spec answer(Workspace.t(), map(), bot: String.t()) :: :ok
  def answer(
        workspace,
        %{"data" => %{"custom_id" => "wardrik_room_" <> action} = data} = interaction,
        opts
      ) do
    room = interaction["channel_id"]
    by = Interaction.member(interaction)

    case act(action, data, workspace, room: room, by: by) do
      {:error, text} -> Interaction.tell(workspace, interaction, text)
      shown -> Interaction.update(workspace, interaction, message(shown, workspace, opts[:bot]))
    end
  end

  defp act("agent", %{"values" => [agent | _rest]}, workspace, opts) do
    case Chat.Rooms.chose(workspace, room: opts[:room], agent: agent, by: opts[:by]) do
      {:ok, binding, offer} -> {:bound, binding, offer}
      {:error, :not_offered} -> {:error, "That agent isn't offered here anymore."}
    end
  end

  defp act("answers:" <> answers, _data, workspace, opts) do
    by = opts[:by]

    case Chat.Rooms.answers(workspace, opts[:room], read_answers(answers), by) do
      {:ok, binding} -> {:bound, binding, find_offer(workspace, binding.agent, by)}
      {:error, :not_bound} -> Chat.Rooms.choices(workspace, by)
    end
  end

  defp act("more:stop", _data, workspace, opts) do
    :ok = Chat.Rooms.leave(workspace, opts[:room], opts[:by])
    :stopped
  end

  defp act("more:" <> _choose, _data, workspace, opts),
    do: Chat.Rooms.choices(workspace, opts[:by])

  defp read_answers("everything"), do: :everything
  defp read_answers(_mentions), do: :mentions

  defp find_offer(workspace, agent, by) do
    workspace
    |> Workspace.list_offered_agents(by)
    |> Enum.find(%Offer{agent: agent}, &(&1.agent == agent))
  end

  @doc "Returns the message that shows a room's binding. `bot` is the bot's user ID."
  @spec message(Chat.Rooms.shown() | :stopped, Workspace.t(), String.t()) :: map()
  def message({:bound, %Binding{answers: answers}, offer}, _workspace, bot) do
    lines =
      ["👋 **#{name_offer(offer)}** answers here now."] ++
        describe(offer) ++ [how(answers, bot) <> " " <> @approving]

    %{
      content: Enum.join(lines, "\n"),
      components: [
        Components.row([
          toggle(answers),
          Components.button("Use another agent", "wardrik_room_more:choose", :secondary),
          Components.button("Stop answering here", "wardrik_room_more:stop", :secondary)
        ])
      ]
    }
  end

  def message({:choose, offers}, _workspace, _bot) do
    listed =
      offers
      |> Enum.take(25)
      |> Enum.map(&list_offer/1)

    content =
      [
        "Which agent should answer here? It answers when mentioned, and you can change that after."
      ]
      |> Enum.concat(listed)
      |> Enum.join("\n")
      |> Text.clip(2_000)

    options = for offer <- offers, do: {get_display_name(offer), offer.agent}

    %{
      content: content,
      components: [
        Components.row([
          Components.menu("wardrik_room_agent", options, placeholder: "Choose an agent")
        ])
      ]
    }
  end

  def message(:none, %Workspace{channel: channel}, _bot) do
    %{
      content: "No agent answers here yet. " <> channel.offering,
      components: [
        Components.row([Components.button("Look again", "wardrik_room_more:choose", :secondary)])
      ]
    }
  end

  def message(:stopped, _workspace, _bot) do
    %{
      content: "No agent answers here now.",
      components: [
        Components.row([
          Components.button("Choose an agent", "wardrik_room_more:choose", :primary)
        ])
      ]
    }
  end

  defp how(:everything, _bot), do: "It answers every message here, each in a thread of its own."

  defp how(:mentions, bot),
    do: "Mention <@#{bot}>, and it answers in a thread under your message."

  defp toggle(:everything),
    do: Components.button("Answer only when mentioned", "wardrik_room_answers:mentions", :primary)

  defp toggle(:mentions),
    do: Components.button("Answer every message", "wardrik_room_answers:everything", :primary)

  defp describe(%Offer{description: description}) when is_binary(description),
    do: ["-# " <> Text.escape(description)]

  defp describe(_offer), do: []

  defp list_offer(%Offer{description: description} = offer) when is_binary(description),
    do: "- **#{name_offer(offer)}**: #{Text.escape(description)}"

  defp list_offer(offer), do: "- **#{name_offer(offer)}**"

  @doc "Returns the name an offer shows: its agent's display name, or else its ID."
  @spec get_display_name(Offer.t()) :: String.t()
  def get_display_name(%Offer{name: name}) when is_binary(name) and name != "", do: name
  def get_display_name(%Offer{agent: agent}), do: agent

  defp name_offer(offer) do
    offer
    |> get_display_name()
    |> Text.escape()
  end
end
