defmodule WardrikTelegram.Feedback do
  @moduledoc """
  Puts thumbs up and down buttons under a reply, and records each press with
  `Wardrik.Chat.rate/2`.

  Each button carries a key to the reply's agent, conversation and run, kept by
  `WardrikTelegram.Payloads`. Only the member who pressed is told it was noted; the agent isn't.
  """

  alias Wardrik.Chat.Outbound
  alias Wardrik.Chat.Rating
  alias Wardrik.Chat.Workspace
  alias WardrikTelegram.Bot
  alias WardrikTelegram.Keyboard
  alias WardrikTelegram.Payloads
  alias WardrikTelegram.Press

  @doc "Returns the row of feedback buttons for `outbound`'s reply, or none when no run wrote it."
  @spec rows(Workspace.t(), Outbound.t()) :: [[Keyboard.button()]]
  def rows(_workspace, %Outbound{run: nil}), do: []

  def rows(workspace, %Outbound{agent: agent, conversation: conversation, run: run}) do
    key = Payloads.put(workspace, %{"g" => agent, "c" => conversation, "r" => run})

    [
      [
        Keyboard.button("👍", "wardrik_feedback:positive:" <> key),
        Keyboard.button("👎", "wardrik_feedback:negative:" <> key)
      ]
    ]
  end

  @doc "Handles a press of a feedback button. Returns `:ignored` for anything else."
  @spec answer(Workspace.t(), map(), Bot.t()) :: :ok | :ignored
  def answer(workspace, %{"data" => "wardrik_feedback:" <> pressed} = query, _bot) do
    with [rated, key] when rated in ["positive", "negative"] <-
           String.split(pressed, ":", parts: 2),
         {:ok, button} <- Payloads.fetch(workspace, key) do
      rating = %Rating{
        member: Press.member(query),
        agent: button["g"],
        conversation: button["c"],
        run: button["r"],
        rating: read_rating(rated)
      }

      said = describe_rating(Wardrik.Chat.rate(workspace, rating))
      Press.tell(workspace, query, said)
    else
      _unreadable -> :ignored
    end
  end

  defp read_rating("positive"), do: :positive
  defp read_rating("negative"), do: :negative

  defp describe_rating(:ok), do: "Thanks, noted."
  defp describe_rating({:error, message}), do: message
end
