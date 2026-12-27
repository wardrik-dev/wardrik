defmodule Wardrik.Chat.Replies do
  @moduledoc """
  Posts agents' answers in each room's threads: progress, replies, calls to decide, and failures.

    * Each room has one process in the cluster. It saves its place in Wardrik's store, so no
      answer is lost to a restart.
    * A failed post is retried with backoff, up to eight times. Later posts wait behind it.
    * A message that comes just after a room's process stops starts the room again. The cluster's
      registry can still name the stopped process for a moment, so the start is tried again up to
      three times, with up to 200 milliseconds between tries.
  """

  alias Wardrik.Chat.Channel
  alias Wardrik.Chat.Replies.Server
  alias Wardrik.Chat.Replies.State
  alias Wardrik.Chat.Workspace

  require Logger

  @starts [attempts: 3, max_wait: 200]

  @doc "Returns the child spec of the supervisor the channel's rooms run under."
  @spec child_spec(Channel.t()) :: Supervisor.child_spec()
  def child_spec(%Channel{} = channel) do
    [
      name: supervisor(channel),
      prefix: "#{channel.name}/replies/",
      backend: {Wardrik.Store.Durable, store: channel.store},
      init_info: %{channel: channel}
    ]
    |> WardrikCore.Backends.Prefixed.options()
    |> DurableServer.Supervisor.child_spec()
    |> Map.put(:id, __MODULE__)
  end

  @doc """
  Starts posting what `:agent` does in `:conversation`, in its thread of `:room`. Idempotent.

      Wardrik.Chat.Replies.follow(workspace,
        room: "C024BE91L",
        agent: "agt_01JF8X5RQ2",
        conversation: "slack.T0123.C024BE91L.1696.1234",
        message: "1696.1234",
        asker: "U0123"
      )

  `:message` is the message about to be asked, and `:asker` the chat app's ID for the member who
  sent it. The run that answers it shows its progress to them.
  """
  @spec follow(Workspace.t(),
          room: String.t(),
          agent: String.t(),
          conversation: String.t(),
          message: String.t(),
          asker: String.t()
        ) :: :ok
  def follow(%Workspace{channel: channel, installation: installation} = workspace, opts) do
    room = Keyword.fetch!(opts, :room)

    child =
      {Server, key: key(workspace, room), initial_state: State.new(installation.workspace, room)}

    {:ok, {pid, _meta}} =
      channel
      |> supervisor()
      |> start(child)

    asked = {Keyword.fetch!(opts, :message), Keyword.fetch!(opts, :asker)}
    GenServer.call(pid, {:follow, hold(opts), asked})
  end

  @doc """
  Posts the calls `:agent` waits on in `:conversation` again, in its thread of `:room`.

      Wardrik.Chat.Replies.remind(workspace,
        room: "C024BE91L",
        agent: "agt_01JF8X5RQ2",
        conversation: "slack.T0123.C024BE91L.1696.1234"
      )
  """
  @spec remind(Workspace.t(), room: String.t(), agent: String.t(), conversation: String.t()) ::
          :ok
  def remind(%Workspace{channel: channel} = workspace, opts) do
    room = Keyword.fetch!(opts, :room)

    supervisor = supervisor(channel)

    case DurableServer.Supervisor.lookup(supervisor, key(workspace, room)) do
      {pid, _meta} -> GenServer.cast(pid, {:remind, hold(opts)})
      nil -> :ok
    end
  end

  defp start(supervisor, child) do
    @starts
    |> WardrikCore.Retry.run(
      fn -> DurableServer.Supervisor.ensure_started_child(supervisor, child) end,
      transient: &transient/1,
      announce: &announce(child, &1)
    )
    |> take_answer()
  end

  defp transient({:error, {:shutdown, {:durable, {:fatal_exit, "invalid lock claim" <> _key}}}}),
    do: :registered

  defp transient(_started), do: nil

  defp announce({_server, opts}, retry) do
    Logger.warning(
      "Starting the room #{Keyword.fetch!(opts, :key)} again in #{retry.wait_ms} ms, try #{retry.attempt} of #{retry.attempts}: the registry still names its last process."
    )
  end

  defp take_answer({:ok, answer}), do: answer
  defp take_answer({:spent, answer, _tries}), do: answer

  defp hold(opts), do: {Keyword.fetch!(opts, :agent), Keyword.fetch!(opts, :conversation)}

  @doc """
  Returns the agent of the run under way in `:conversation`, in its thread of `:room`, and who
  asked for it. `:error` if none is.

      Wardrik.Chat.Replies.find_run(workspace, room: "C024BE91L", conversation: "slack.T0123...")
      #=> {:ok, %{agent: "agt_01JF8X5RQ2", asked_by: "user_42"}}
  """
  @spec find_run(Workspace.t(), room: String.t(), conversation: String.t()) ::
          {:ok, %{agent: String.t(), asked_by: String.t() | nil}} | :error
  def find_run(%Workspace{channel: channel} = workspace, opts) do
    room = Keyword.fetch!(opts, :room)

    supervisor = supervisor(channel)

    case DurableServer.Supervisor.lookup(supervisor, key(workspace, room)) do
      {pid, _meta} -> GenServer.call(pid, {:find_run, Keyword.fetch!(opts, :conversation)})
      nil -> :error
    end
  end

  @doc """
  Returns every A2UI message about the surface `:surface` that `:agent` showed in `:conversation`,
  in its thread of `:room`, oldest first. `:error` if the room's saved state doesn't hold it.

      Wardrik.Chat.Replies.find_surface(workspace,
        room: "C024BE91L",
        agent: "agt_01JF8X5RQ2",
        conversation: "slack.T0123.C024BE91L.1696.1234",
        surface: "order"
      )
      #=> {:ok, [%{"version" => "1.0", "createSurface" => %{"surfaceId" => "order", ...}}, ...]}
  """
  @spec find_surface(Workspace.t(),
          room: String.t(),
          agent: String.t(),
          conversation: String.t(),
          surface: String.t()
        ) :: {:ok, [map()]} | :error
  def find_surface(%Workspace{channel: channel} = workspace, opts) do
    room = Keyword.fetch!(opts, :room)
    asked = {:find_surface, hold(opts), Keyword.fetch!(opts, :surface)}

    supervisor = supervisor(channel)

    case DurableServer.Supervisor.lookup(supervisor, key(workspace, room)) do
      {pid, _meta} -> GenServer.call(pid, asked)
      nil -> :error
    end
  end

  @doc "Stops posting in `room` and deletes its saved position."
  @spec forget(Workspace.t(), String.t()) :: :ok
  def forget(%Workspace{channel: channel} = workspace, room) do
    supervisor = supervisor(channel)

    _deleted =
      DurableServer.Supervisor.terminate_and_delete_child(supervisor, key(workspace, room))

    :ok
  end

  defp supervisor(%Channel{wardrik: wardrik, name: name}),
    do: Module.concat([wardrik, "Channels", name, "Replies"])

  defp key(%Workspace{installation: installation}, room),
    do: installation.workspace <> "/" <> room
end
