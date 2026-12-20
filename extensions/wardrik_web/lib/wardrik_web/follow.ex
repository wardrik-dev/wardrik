defmodule WardrikWeb.Follow do
  @moduledoc """
  Keeps a LiveView up to date with a streamed operation.

  When events arrive, it reloads the view. It reloads at most once every 250 ms. Streamed text,
  as a `wardrik.message.delta` event or a timeline's `"delta"`, and progress updates don't change
  what a reload shows, so they don't reload it.

      def mount(_params, _session, socket),
        do: {:ok, socket |> load() |> WardrikWeb.Follow.start("events.list", %{})}

      def handle_info({WardrikWeb.Follow, _message} = message, socket),
        do: {:noreply, WardrikWeb.Follow.handle(message, socket, &load/1)}

    * The stream starts only once the LiveView is connected.
    * The stream runs in a task linked to the LiveView. When one exits, the other exits too.
    * `@live` is `true` while the stream is open. When the stream fails or ends, `@live` is
      `false` and `@stopped` gives the reason.
    * If the server closes the stream or is unavailable, the stream starts again after 5 seconds,
      from the last event that the page received.
  """

  import Phoenix.Component, only: [assign: 3]

  @wait 250
  @retry 5_000
  @quiet ~w(wardrik.message.delta wardrik.reasoning.delta wardrik.tool_call.progress wardrik.subagent.progress)

  @doc """
  Streams events for every agent the scope can see, using `events.list`.

  Agents created later are included the next time the view mounts.
  """
  @spec agents(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def agents(socket) do
    case Wardrik.Scope.run(socket.assigns.scope, "agents.list", %{}) do
      {:ok, %{"agents" => [_ | _] = agents}} ->
        ids =
          agents
          |> Enum.map(& &1["id"])
          |> Enum.uniq()

        start(socket, "events.list", %{"agents" => ids})

      _none ->
        socket
        |> assign(:live, false)
        |> assign(:due, false)
        |> assign(:stopped, "No agents to watch.")
    end
  end

  @doc """
  Starts streaming operation `id` with `input`, in the socket's scope.

  It takes the place of the stream that the page had.
  """
  @spec start(Phoenix.LiveView.Socket.t(), String.t(), map()) :: Phoenix.LiveView.Socket.t()
  def start(socket, id, input) do
    socket =
      socket
      |> stop(nil)
      |> assign(:followed, {id, input})

    if Phoenix.LiveView.connected?(socket), do: start_task(socket, id, input), else: socket
  end

  defp start_task(socket, id, input) do
    {lv, scope} = {self(), socket.assigns.scope}
    # It is linked to the page, and ends with it.
    # credo:disable-for-next-line Wardrik.Credo.Check.SupervisedProcesses
    {:ok, task} = Task.start_link(fn -> follow(lv, scope, id, input) end)

    socket
    |> assign(:live, true)
    |> assign(:follower, task)
  end

  @doc "Stops the page's stream. `why` is the reason that the page shows."
  @spec stop(Phoenix.LiveView.Socket.t(), String.t() | nil) :: Phoenix.LiveView.Socket.t()
  def stop(socket, why) do
    stop_task(socket.assigns[:follower])

    socket
    |> assign(:follower, nil)
    |> assign(:live, false)
    |> assign(:due, false)
    |> assign(:stopped, why)
  end

  defp stop_task(nil), do: :ok

  defp stop_task(task) do
    Process.unlink(task)
    Process.exit(task, :kill)
  end

  @doc "Starts the page's last stream again from where it stopped, and reloads the page."
  @spec resume(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def resume(%{assigns: %{followed: {id, input}}} = socket) do
    send(self(), {__MODULE__, :reload})
    start(socket, id, input)
  end

  def resume(socket), do: socket

  @doc """
  Handles a message sent by the stream.

  It calls `reload` with the socket after events arrive. If you pass `:on_event`, it calls it
  with each event.
  """
  @spec handle({module(), term()}, Phoenix.LiveView.Socket.t(), (term() -> term()), keyword()) ::
          Phoenix.LiveView.Socket.t()
  def handle(message, socket, reload, opts \\ [])

  def handle({__MODULE__, {:event, event, cursor}}, socket, _reload, opts) do
    socket = keep_cursor(socket, cursor)
    socket = Keyword.get(opts, :on_event, fn _event, socket -> socket end).(event, socket)

    if socket.assigns.due or quiet?(event) do
      socket
    else
      Process.send_after(self(), {__MODULE__, :reload}, @wait)
      assign(socket, :due, true)
    end
  end

  def handle({__MODULE__, :reload}, socket, reload, _opts) do
    socket
    |> assign(:due, false)
    |> reload.()
  end

  def handle({__MODULE__, {:refused, why}}, socket, _reload, _opts), do: stop(socket, why)

  def handle({__MODULE__, {:lost, why}}, socket, _reload, _opts) do
    Process.send_after(self(), {__MODULE__, :retry}, @retry)
    stop(socket, why)
  end

  def handle({__MODULE__, :retry}, %{assigns: %{live: false}} = socket, _reload, _opts),
    do: resume(socket)

  def handle({__MODULE__, :retry}, socket, _reload, _opts), do: socket

  defp quiet?(%{"delta" => _text}), do: true
  defp quiet?(event), do: event["type"] in @quiet

  defp keep_cursor(%{assigns: %{followed: {id, input}}} = socket, cursor) when is_binary(cursor),
    do: assign(socket, :followed, {id, Map.put(input, "after", cursor)})

  defp keep_cursor(socket, _cursor), do: socket

  defp follow(lv, scope, id, input) do
    case Wardrik.Scope.stream(scope, id, input) do
      {:ok, stream} ->
        Enum.each(stream, fn {event, cursor} ->
          send(lv, {__MODULE__, {:event, event, cursor}})
        end)

        send(lv, {__MODULE__, {:lost, "The event stream closed."}})

      {:error, %{type: :unavailable, message: message}} ->
        send(lv, {__MODULE__, {:lost, message}})

      {:error, error} ->
        send(lv, {__MODULE__, {:refused, error.message}})
    end
  end
end
