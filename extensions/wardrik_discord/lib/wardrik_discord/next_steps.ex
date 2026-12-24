defmodule WardrikDiscord.NextSteps do
  @moduledoc """
  Shows the questions a run suggested as buttons under its reply. See
  `Wardrik.Chat.Prompts.suggest_next/2`.

  When a member presses one, the thread gets a message saying what they asked, and the agent gets
  the question as if they had typed it. The buttons then go away.

  Discord shows at most five buttons in a row, and a label of at most 80 characters. A longer
  question shows cut, and the agent still gets all of it.
  """

  alias Wardrik.Chat.Inbound
  alias Wardrik.Chat.Outbound
  alias Wardrik.Chat.Workspace
  alias WardrikDiscord.Components
  alias WardrikDiscord.Interaction
  alias WardrikDiscord.Payloads
  alias WardrikDiscord.Text

  @shown 5
  @action "wardrik_prompt:"

  @doc "Returns the row of question buttons to show under a reply, or none."
  @spec rows(Workspace.t(), Outbound.t()) :: [map()]
  def rows(_workspace, %Outbound{prompts: []}), do: []

  def rows(workspace, %Outbound{prompts: prompts} = outbound) do
    buttons =
      prompts
      |> Enum.take(@shown)
      |> Enum.map(&build_button(workspace, outbound, &1))

    [Components.row(buttons)]
  end

  defp build_button(workspace, outbound, prompt) do
    key = Payloads.put(workspace, %{"q" => prompt, "r" => outbound.room, "t" => outbound.thread})
    Components.button(prompt, @action <> key, :secondary)
  end

  @doc "Handles a press of one of the question buttons."
  @spec answer(Workspace.t(), map(), keyword()) :: :ok | :ignored
  def answer(workspace, %{"data" => %{"custom_id" => @action <> key}} = interaction, _opts) do
    case Payloads.fetch(workspace, key) do
      {:ok, %{"q" => _prompt} = button} -> ask(workspace, interaction, button)
      :error -> Interaction.tell(workspace, interaction, "That question isn't offered anymore.")
    end
  end

  defp ask(workspace, interaction, %{"q" => prompt, "r" => room, "t" => thread}) do
    member = Interaction.member(interaction)
    place = interaction["channel_id"]
    said = "<@#{member.id}> asked: #{Text.escape(prompt)}"
    _removed = Interaction.update(workspace, interaction, drop_prompts(interaction))

    with {:ok, %{"id" => id}} <-
           WardrikDiscord.API.post_message(workspace, place, %{content: said}) do
      inbound = %Inbound{
        room: room,
        thread: thread,
        id: id,
        sender: member,
        text: prompt,
        mentioned?: true,
        direct?: room == thread
      }

      workspace
      |> Wardrik.Chat.answer_inbound(inbound)
      |> tell_refusal(workspace, place)
    end

    :ok
  end

  defp drop_prompts(%{"message" => message}) do
    rows =
      for row <- Map.get(message, "components", []),
          not Enum.any?(
            row["components"] || [],
            &String.starts_with?(&1["custom_id"] || "", @action)
          ),
          do: row

    %{content: message["content"], components: rows}
  end

  defp tell_refusal({:error, why}, workspace, place) do
    _said = WardrikDiscord.API.post_message(workspace, place, %{content: "⚠️ " <> why})
    :ok
  end

  defp tell_refusal(_asked, _workspace, _place), do: :ok
end
