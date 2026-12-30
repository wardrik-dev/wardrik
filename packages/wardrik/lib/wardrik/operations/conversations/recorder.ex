defmodule Wardrik.Operations.Conversations.Recorder do
  @moduledoc """
  Writes the record of each conversation as its messages arrive. Each node runs one recorder,
  which records the messages of the conversations that run on that node. See
  `Wardrik.Operations.Conversations`.

  [Talk to agents](talking.md) introduces conversations.

  When the recorder starts, it creates the records that saved conversations don't have yet. Then it
  moves the digests that earlier releases kept in agents' workspaces: see
  `Wardrik.Digest.move_files/1`. If the
  recorder misses a message while it is down, the record's `last_message_at` is updated at the
  conversation's next message.
  """

  use GenServer

  alias Wardrik.Operations.Conversations

  @doc "Starts the recorder of this node."
  @spec start_link(Wardrik.t()) :: GenServer.on_start()
  def start_link(wardrik), do: GenServer.start_link(__MODULE__, wardrik, name: name(wardrik.name))

  @doc "Returns the process name of the recorder of the Wardrik instance named `name`."
  @spec name(atom()) :: atom()
  def name(name), do: Module.concat(name, ConversationRecorder)

  @impl GenServer
  def init(wardrik), do: {:ok, wardrik, {:continue, :catch_up}}

  @impl GenServer
  def handle_continue(:catch_up, wardrik) do
    :ok = Conversations.catch_up(wardrik)
    :ok = Wardrik.Digest.move_files(wardrik)
    {:noreply, wardrik}
  end

  @impl GenServer
  def handle_cast({:message, event}, wardrik) do
    :ok = Conversations.note_message(wardrik, event)
    {:noreply, wardrik}
  end
end
