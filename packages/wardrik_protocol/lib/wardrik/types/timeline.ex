defmodule Wardrik.Timeline do
  @moduledoc """
  An agent's conversation for a person to read, oldest first.

  `Wardrik.Agent.timeline/2` returns it. [Talk to agents](https://hexdocs.pm/wardrik/talking.html)
  introduces conversations and runs.

  Each of `items` is the protocol's map of a message (`kind` `"user"`) or of a run with its steps
  (`kind` `"run"`). `more` says whether older items remain, when `agent.timeline` was asked for
  only the newest.
  """

  use Wardrik.Type, schema: ["timeline"], fields: [items: "items", more: "more", cursor: "cursor"]
end
