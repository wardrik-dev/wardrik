defmodule WardrikDiscord.Gateway.Connection do
  @moduledoc """
  One WebSocket connection to Discord's gateway. `WardrikDiscord.Gateway` starts it and gets each
  event it takes.

    * Identifies with the bot's token, or resumes the session it's given.
    * Sends a heartbeat as often as Discord asks. Closes when a heartbeat goes unanswered, so the
      gateway can connect again.
    * Closes with code 4000 when the session can be resumed. Discord ends a session that a client
      closes with 1000 or 1001.
    * Sends its owner `{:dispatch, type, data, sequence}` for each event, and `:invalid_session`
      when Discord won't resume the session.
  """

  use WebSockex

  alias WardrikDiscord.Gateway.Frame
  alias WardrikDiscord.Gateway.Session

  @resumable {4000, "resuming"}

  @doc """
  Connects to `url`, for `:owner`. Identifies with `:token` and `:intents`, or resumes
  `:session` when it isn't `nil`.
  """
  @spec start_link(String.t(),
          owner: pid(),
          token: String.t(),
          intents: non_neg_integer(),
          session: Session.t() | nil
        ) :: {:ok, pid()} | {:error, term()}
  def start_link(url, opts) do
    state = %{
      owner: Keyword.fetch!(opts, :owner),
      token: Keyword.fetch!(opts, :token),
      intents: Keyword.fetch!(opts, :intents),
      session: Keyword.fetch!(opts, :session),
      sequence: get_sequence(opts[:session]),
      acked: true
    }

    WebSockex.start_link(url, __MODULE__, state)
  end

  defp get_sequence(nil), do: nil
  defp get_sequence(%Session{sequence: sequence}), do: sequence

  @impl WebSockex
  def handle_frame({:text, text}, state) do
    text
    |> Frame.read()
    |> handle_read(state)
  end

  def handle_frame(_frame, state), do: {:ok, state}

  defp handle_read({:hello, interval}, state) do
    first = trunc(interval * :rand.uniform())
    Process.send_after(self(), {:heartbeat, interval}, first)
    {:reply, start_session(state), state}
  end

  defp handle_read({:dispatch, type, data, sequence}, state) do
    send(state.owner, {:dispatch, type, data, sequence})
    {:ok, %{state | sequence: sequence}}
  end

  defp handle_read(:heartbeat, state), do: {:reply, Frame.heartbeat(state.sequence), state}
  defp handle_read(:ack, state), do: {:ok, %{state | acked: true}}
  defp handle_read(:reconnect, state), do: {:close, @resumable, state}

  defp handle_read({:invalid_session, true}, state), do: {:close, @resumable, state}

  defp handle_read({:invalid_session, false}, state) do
    send(state.owner, :invalid_session)
    {:close, state}
  end

  defp handle_read(:ignore, state), do: {:ok, state}

  defp start_session(%{session: nil, token: token, intents: intents}),
    do: Frame.identify(token, intents)

  defp start_session(%{session: session, token: token}), do: Frame.resume(token, session)

  @impl WebSockex
  def handle_info({:heartbeat, interval}, %{acked: true} = state) do
    Process.send_after(self(), {:heartbeat, interval}, interval)
    {:reply, Frame.heartbeat(state.sequence), %{state | acked: false}}
  end

  def handle_info({:heartbeat, _interval}, state), do: {:close, @resumable, state}

  @impl WebSockex
  def handle_disconnect(_status, state), do: {:ok, state}
end
