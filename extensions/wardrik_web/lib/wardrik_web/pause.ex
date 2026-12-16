defmodule WardrikWeb.Pause do
  @moduledoc """
  Pauses a page that nobody has used for the dashboard's `:pause_after` time.

  A paused page sends no requests to the server, so a server that sleeps when it's idle can sleep
  while the page is open:

    * The page's stream stops. See `WardrikWeb.Follow`.
    * The page doesn't receive `:refresh` messages. A page that reads its data again on a timer must
      use that message.

  The page resumes when the person clicks, submits a form, opens a tab or returns to the browser
  window. It then reads its data again.
  """

  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1]

  alias Phoenix.LiveView.Socket
  alias WardrikWeb.Follow

  @resume "wardrik:resume"

  @doc "Returns the event that resumes a page and does nothing else."
  @spec resume_event() :: String.t()
  def resume_event, do: @resume

  @doc "Pauses the page after the dashboard's `:pause_after` time, unless it's `nil`."
  @spec attach(Socket.t(), WardrikWeb.Dashboard.t()) :: Socket.t()
  def attach(socket, %{pause_after: nil}), do: assign(socket, paused: false, pause_timer: nil)

  def attach(socket, _dashboard) do
    socket
    |> assign(paused: false, pause_timer: nil)
    |> attach_hook(:pause, :handle_event, &handle_event/3)
    |> attach_hook(:pause, :handle_params, &handle_params/3)
    |> attach_hook(:pause, :handle_info, &handle_info/2)
  end

  defp handle_event(@resume, _params, socket), do: {:halt, resume(socket)}
  defp handle_event(_event, _params, socket), do: {:cont, resume(socket)}

  defp handle_params(_params, _uri, socket), do: {:cont, resume(socket)}

  defp handle_info({__MODULE__, :pause}, socket) do
    socket =
      socket
      |> Follow.stop("Updates are paused.")
      |> assign(paused: true)

    {:halt, socket}
  end

  defp handle_info(:refresh, %{assigns: %{paused: true}} = socket), do: {:halt, socket}
  defp handle_info({Follow, _message}, %{assigns: %{paused: true}} = socket), do: {:halt, socket}
  defp handle_info(_message, socket), do: {:cont, socket}

  defp resume(%{assigns: %{paused: true}} = socket) do
    socket
    |> assign(paused: false)
    |> Follow.resume()
    |> restart_timer()
  end

  defp resume(socket), do: restart_timer(socket)

  defp restart_timer(%{assigns: %{pause_timer: timer, dashboard: dashboard}} = socket) do
    if timer, do: Process.cancel_timer(timer)

    if connected?(socket) do
      timer = Process.send_after(self(), {__MODULE__, :pause}, dashboard.pause_after)
      assign(socket, pause_timer: timer)
    else
      socket
    end
  end
end
