defmodule WardrikTelegram.Progress do
  @moduledoc """
  Shows what a run does while it works.

    * In a private chat, one silent message lists the run's steps, and changes as the run goes on.
      The message goes away when the run ends.
    * In a group, the chat shows only that the bot is typing. Telegram takes at most 20 messages a
      minute from a bot in a group, and everyone there would see each step.

  The progress ID is the message's ID.
  """

  alias Wardrik.Chat.Outbound
  alias Wardrik.Chat.Step
  alias Wardrik.Chat.Workspace
  alias WardrikTelegram.API
  alias WardrikTelegram.Keyboard
  alias WardrikTelegram.Text
  alias WardrikTelegram.Threads

  @quiet 10
  @details_tail 200
  @shown_steps 12

  @doc """
  Shows the steps of `outbound`, a `{:progress, steps}`. Returns the ID of a message it posted.
  """
  @spec show(Workspace.t(), Outbound.t()) :: :ok | {:ok, String.t()} | {:error, term()}
  def show(workspace, %Outbound{room: room, body: {:progress, steps}} = outbound) do
    typing = %{chat_id: room, action: "typing"}
    _typing = API.request_in(workspace, "sendChatAction", typing, retry: false)
    show_steps(workspace, outbound, steps)
  end

  defp show_steps(_workspace, %Outbound{room: "-" <> _group}, _steps), do: :ok

  defp show_steps(workspace, %Outbound{progress: nil} = outbound, steps) do
    message =
      steps
      |> build_message()
      |> Map.put(:disable_notification, true)

    Threads.post(workspace, message, room: outbound.room, thread: outbound.thread)
  end

  defp show_steps(workspace, %Outbound{room: room, progress: id}, steps) do
    message = build_message(steps)
    API.edit_message(workspace, message, room: room, id: id, req_options: [retry: false])
  end

  @doc "Removes the steps of `outbound`'s run, once the run ended."
  @spec remove(Workspace.t(), Outbound.t()) :: :ok
  def remove(_workspace, %Outbound{progress: nil}), do: :ok

  def remove(workspace, %Outbound{room: room, progress: id}),
    do: API.delete_message(workspace, room, id)

  defp build_message(steps) do
    now = DateTime.utc_now()

    steps
    |> Enum.take(-@shown_steps)
    |> Enum.map_join("\n", &describe_step(&1, now))
    |> Keyboard.message([])
  end

  defp describe_step(%Step{details: ""} = step, now),
    do: "#{icon(step.status)} #{title(step, now)}"

  defp describe_step(step, now) do
    tail =
      step.details
      |> String.slice(-@details_tail, @details_tail)
      |> String.replace("\n", " ")
      |> Text.escape()

    "#{icon(step.status)} #{title(step, now)}\n<i>#{tail}</i>"
  end

  defp icon(:running), do: "⏳"
  defp icon(:waiting), do: "✋"
  defp icon(:done), do: "✅"
  defp icon(:failed), do: "❌"

  defp title(%Step{status: :running} = step, now) do
    if DateTime.diff(now, step.since) >= @quiet,
      do: "#{clip_title(step)} · #{Step.duration(step, now)}",
      else: clip_title(step)
  end

  defp title(step, _now), do: clip_title(step)

  defp clip_title(step) do
    step.title
    |> Text.clip(60)
    |> Text.escape()
  end
end
