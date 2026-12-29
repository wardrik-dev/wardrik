defmodule Wardrik.Forgotten do
  @moduledoc """
  The result of forgetting many agents. `forgotten` lists the IDs forgotten. `kept` and `failed`
  list `{id, why}` pairs.

  `Wardrik.Agents.forget/2` returns it. [Define
  agents](https://hexdocs.pm/wardrik/definitions.html) introduces agents and their definitions.
  """

  use Wardrik.Type,
    schema: ["forgotten"],
    fields: [forgotten: "forgotten", kept: {"kept", :reasons}, failed: {"failed", :reasons}]
end
