defmodule WardrikDiscord.Feedback do
  @moduledoc """
  Puts thumbs up and down buttons under a reply, and records each press with
  `Wardrik.Chat.rate/2`.

  Each button carries a key to the reply's agent, conversation and run, kept by
  `WardrikDiscord.Payloads`. Only the member who pressed is told it was noted; the agent isn't.
  """

  alias Wardrik.Chat.Outbound
  alias Wardrik.Chat.Rating
  alias Wardrik.Chat.Workspace
  alias WardrikDiscord.Components
  alias WardrikDiscord.Interaction
  alias WardrikDiscord.Payloads

  @doc "Returns the feedback buttons for `outbound`'s reply."
  @spec buttons(Workspace.t(), Outbound.t()) :: [map()]
  def buttons(workspace, %Outbound{agent: agent, conversation: conversation, run: run}) do
    key = Payloads.put(workspace, %{"g" => agent, "c" => conversation, "r" => run})

    [
      Components.button("👍 Good answer", "wardrik_feedback:positive:" <> key, :secondary),
      Components.button("👎 Bad answer", "wardrik_feedback:negative:" <> key, :secondary)
    ]
  end

  @doc "Handles a press of a feedback button. Returns `:ignored` for anything else."
  @spec answer(Workspace.t(), map(), keyword()) :: :ok | :ignored
  def answer(
        workspace,
        %{"data" => %{"custom_id" => "wardrik_feedback:" <> pressed}} = interaction,
        _opts
      ) do
    with [rated, key] when rated in ["positive", "negative"] <-
           String.split(pressed, ":", parts: 2),
         {:ok, button} <- Payloads.fetch(workspace, key) do
      rating = %Rating{
        member: Interaction.member(interaction),
        agent: button["g"],
        conversation: button["c"],
        run: button["r"],
        rating: read_rating(rated)
      }

      said = describe_rating(Wardrik.Chat.rate(workspace, rating))
      Interaction.tell(workspace, interaction, said)
    else
      _unreadable -> :ignored
    end
  end

  defp read_rating("positive"), do: :positive
  defp read_rating("negative"), do: :negative

  defp describe_rating(:ok), do: "Thanks, noted."
  defp describe_rating({:error, message}), do: message
end
