defmodule Wardrik.Operations.Conversations.Access do
  @moduledoc """
  The people who may read a conversation: everyone who may read its agent, or only its
  participants. The first message of a conversation decides it. See `Wardrik.Operations.Privacy`.

  [Talk to agents](talking.md) introduces conversations.
  """

  alias Wardrik.Scope

  @typedoc "Everyone who may read the agent, or only the IDs of the conversation's participants."
  @type t() :: :shared | {:private, [String.t()]}

  @doc """
  Returns who reads a conversation whose first message is `data`, in the encoding of the
  `message.created` event.

    * A message sent for a person, by a scope whose context has `:acts_for`, starts a
      conversation private to that person.
    * A trigger or another agent starts a shared conversation.
    * A person on a channel starts a private conversation when they ask for one, such as in a
      direct message, and a shared one otherwise.
    * A person who sends the message directly, or through an app that acts for them, starts a
      private conversation.
  """
  @spec choose(map()) :: t()
  def choose(%{"for" => id}), do: {:private, [id]}
  def choose(%{"trigger" => _trigger}), do: :shared
  def choose(%{"via" => %{"agent" => _agent}}), do: :shared
  def choose(%{"sender" => %{"id" => id}, "private" => true}), do: {:private, [id]}
  def choose(%{"via" => %{"channel" => _channel}}), do: :shared
  def choose(%{"via" => %{"declaration" => _file}}), do: :shared
  def choose(%{"sender" => %{"id" => id}}), do: {:private, [id]}
  def choose(_data), do: :shared

  @doc """
  Returns whether `scope` reads a conversation with `access`.

  A person reads the private conversations they take part in. An agent reads them only when its
  context has that person as `:acts_for`, also when the agent belongs to the person, because its
  answer may go to a conversation that others read. See `Wardrik.Operations.Privacy`.
  """
  @spec reads?(Scope.t(), t()) :: boolean()
  def reads?(_scope, :shared), do: true

  def reads?(%Scope{actor: {:agent, _id}, context: context}, {:private, ids}),
    do: Map.get(context, :acts_for) in ids

  def reads?(%Scope{principal: %{id: id}, context: context}, {:private, ids}),
    do: id in ids or Map.get(context, :acts_for) in ids

  def reads?(_scope, {:private, _ids}), do: false
end
