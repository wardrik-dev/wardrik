defmodule WardrikCore.ContentBlocks do
  @moduledoc false

  # Anthropic's API refuses an answer with thinking whose blocks come back in another order, so
  # ReqLLM keeps the blocks as they came in the message's metadata. Beside them it keeps a snapshot
  # of the message's own fields, and sends the blocks back only while the fields still match it.

  alias ReqLLM.Message

  @blocks :anthropic_content_blocks
  @snapshot :anthropic_content_snapshot
  @fields [:content, :reasoning_details, :tool_calls]

  @doc "Removes the blocks and their snapshot from a message."
  @spec drop(Message.t()) :: Message.t()
  def drop(%Message{} = message),
    do: %{message | metadata: Map.drop(message.metadata, [@blocks, @snapshot])}

  @doc """
  Removes the snapshot, which repeats the message's own fields, from a message that's stored. Removes
  the blocks too if the fields changed since, because they aren't sent back then.
  """
  @spec drop_snapshot(Message.t()) :: Message.t()
  def drop_snapshot(%Message{metadata: %{@snapshot => snapshot}} = message) do
    if Map.take(message, @fields) == snapshot,
      do: %{message | metadata: Map.delete(message.metadata, @snapshot)},
      else: drop(message)
  end

  def drop_snapshot(%Message{} = message), do: message

  @doc "Adds the snapshot to a stored message that has blocks."
  @spec add_snapshot(Message.t()) :: Message.t()
  def add_snapshot(%Message{metadata: %{@blocks => _blocks}} = message) do
    snapshot = Map.take(message, @fields)
    %{message | metadata: Map.put(message.metadata, @snapshot, snapshot)}
  end

  def add_snapshot(%Message{} = message), do: message
end
