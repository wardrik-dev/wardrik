defmodule Wardrik.Server.Offer do
  @moduledoc """
  The tools that a worker offers to agents. `c:Wardrik.Server.offer/1` gets the `tools` in the
  shape that MCP's `tools/list` returns, the worker's `scope`, and the time that the worker
  connected, `since`.

  A worker is a program that runs tools for agents from outside the app: see
  [HTTP](https://hexdocs.pm/wardrik/http.html).

  `since` is in `System.system_time/0` units. Where workers of several principals offer a tool of
  the same name, the agent gets the tool of the worker that connected first. A worker that lists
  its tools again sends the same `since`, so that it keeps its place.

      %Wardrik.Server.Offer{scope: scope, tools: tools, since: System.system_time()}
  """

  @enforce_keys [:scope, :tools, :since]
  defstruct [:scope, :tools, :since]

  @type t() :: %__MODULE__{scope: Wardrik.Scope.t(), tools: [map()], since: integer()}
end
