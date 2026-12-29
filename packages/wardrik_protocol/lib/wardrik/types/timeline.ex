defmodule Wardrik.Timeline do
  @moduledoc """
  A conversation in the form that a chat page shows it: each message, and what the agent did to
  answer it, with the oldest first.

  `Wardrik.Agent.timeline/2` returns it. [Talk to agents](https://hexdocs.pm/wardrik/talking.html)
  introduces conversations and runs.

  Each of `items` is the protocol's map of a message (`kind` `"user"`) or of a run with its steps
  (`kind` `"run"`). `more` says whether older items remain, when `agent.timeline` was asked for
  only the newest.
  """

  use Wardrik.Type, schema: ["timeline"], fields: [items: "items", more: "more", cursor: "cursor"]
end
