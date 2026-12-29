defmodule Wardrik.Tool.UnavailableError do
  @moduledoc """
  Raised by a tool when its call didn't run because what runs it isn't there now, such as a worker
  that hasn't connected or a server that isn't reachable.

  `Wardrik.Tool` describes a tool's `run` function, and [Tools](tools.md) covers how a tool
  reports other failures.

  The call is retried whatever the tool's annotations say, because a call that didn't run is safe
  to try again. The waits are the agent's `:retries`. See `WardrikCore.Retry`.
  """
  defexception [:message]
end
