defmodule Wardrik.Timeline do
  @moduledoc """
  An agent's conversation as a person reads it, oldest first.

  Each of `items` is the protocol's map of a message (`kind` `"user"`) or of a run with its steps
  (`kind` `"run"`). `more` says whether older items remain, when `agent.timeline` was asked for
  only the newest.
  """

  use Wardrik.Type, schema: ["timeline"], fields: [items: "items", more: "more", cursor: "cursor"]
end
