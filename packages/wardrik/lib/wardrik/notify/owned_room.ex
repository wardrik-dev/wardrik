defmodule Wardrik.Notify.OwnedRoom do
  @options [
    channel: [type: :string, required: true, doc: "The channel's name."],
    room: [type: :string, required: true, doc: "The channel's name for the room."],
    owner: [type: :string, required: true, doc: "Who keeps it."]
  ]

  # The moduledoc lists the options from the schema above.
  # credo:disable-for-next-line Credo.Check.Readability.StrictModuleLayout
  @moduledoc """
  Posts notices to a room that an owner keeps as a notify target. See `Wardrik.NotifyTargets`.

  It posts with `Wardrik.Notify.Room`, in the workspace that `Wardrik.Resolved`'s `:channels` gives
  the agent. A channel already posts what an agent does in a conversation that is a thread in one of
  its rooms, such as a reminder that a person asked for there. A notice about such a conversation
  isn't posted again.

  ## Options

  #{NimbleOptions.docs(@options)}
  """

  @behaviour Wardrik.Notify

  alias Wardrik.Chat.Workspace
  alias Wardrik.Notify.Room

  @impl Wardrik.Notify
  def schema, do: @options

  @impl Wardrik.Notify
  def deliver(notice, opts) do
    wardrik = Wardrik.Instance.fetch!(opts[:wardrik])

    with {:ok, resolved} <- Wardrik.Resolver.resolve_current(wardrik, notice.agent) do
      if Enum.any?(resolved.channels, &Workspace.thread_in?(&1, notice.conversation)),
        do: :ok,
        else: Room.deliver(notice, Keyword.delete(opts, :owner))
    end
  end
end
