defmodule WardrikDiscord.Progress do
  @moduledoc """
  Shows a run's steps in its thread, in one message that is edited as the run goes on.

    * Each step is a line with its state, and the end of its details under it.
    * A step that runs quietly for ten seconds or more shows how long it has run.
    * The thread shows that the bot is typing each time the message changes.
    * The reply is posted on its own, after the steps.

  The progress ID is the message's ID.
  """

  alias Wardrik.Chat.Outbound
  alias Wardrik.Chat.Step
  alias Wardrik.Chat.Workspace
  alias WardrikDiscord.API
  alias WardrikDiscord.Text
  alias WardrikDiscord.Threads

  @quiet 10
  @details_tail 200
  @unknown_message 10_008

  @doc """
  Shows the steps of `outbound`, a `{:progress, steps}`. Returns the ID of a message it posted.
  """
  @spec show(Workspace.t(), Outbound.t()) :: :ok | {:ok, String.t()} | {:error, term()}
  def show(workspace, %Outbound{body: {:progress, steps}, progress: nil} = outbound),
    do: post_steps(workspace, outbound, steps)

  def show(workspace, %Outbound{body: {:progress, steps}, progress: id} = outbound) do
    place = Threads.locate(outbound.room, outbound.thread)
    _typing = API.request_in(workspace, :post, "/channels/#{place}/typing")

    case API.edit_message(workspace, place, id, build_message(steps)) do
      {:ok, _edited} -> :ok
      {:error, {:discord, @unknown_message, _message}} -> post_steps(workspace, outbound, steps)
      {:error, reason} -> {:error, reason}
    end
  end

  defp post_steps(workspace, outbound, steps) do
    message = build_message(steps)

    with {:ok, %{"id" => id}} <-
           Threads.post(workspace, message, room: outbound.room, thread: outbound.thread),
         do: {:ok, id}
  end

  defp build_message(steps) do
    now = DateTime.utc_now()

    content =
      steps
      |> Enum.map_join("\n", &describe_step(&1, now))
      |> Text.clip(2_000)

    %{content: content}
  end

  defp describe_step(%Step{details: ""} = step, now),
    do: "#{icon(step.status)} #{title(step, now)}"

  defp describe_step(step, now) do
    tail =
      step.details
      |> String.slice(-@details_tail, @details_tail)
      |> String.replace("\n", " ")
      |> Text.escape()

    "#{icon(step.status)} #{title(step, now)}\n-# " <> tail
  end

  defp icon(:running), do: "⏳"
  defp icon(:waiting), do: "✋"
  defp icon(:done), do: "✅"
  defp icon(:failed), do: "❌"

  defp title(%Step{status: :running} = step, now) do
    if DateTime.diff(now, step.since) >= @quiet,
      do: "#{Text.escape(step.title)} · #{Step.duration(step, now)}",
      else: Text.escape(step.title)
  end

  defp title(step, _now), do: Text.escape(step.title)
end
