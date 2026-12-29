defmodule Wardrik.Triggers.Target.Secret do
  @moduledoc """
  A secret that a trigger needs, such as the one that signs a webhook's requests.
  `c:Wardrik.Triggers.Target.resolve_secret/2` gets the secret's `name` and the `agent` that holds
  it. A webhook names it as `${NAME}`.

  [Triggers](triggers.md) introduces webhooks and their secrets.

      %Wardrik.Triggers.Target.Secret{agent: "agt_triage", name: "GITHUB_WEBHOOK_SECRET"}
  """

  @enforce_keys [:agent, :name]
  defstruct [:agent, :name]

  @type t() :: %__MODULE__{agent: String.t(), name: String.t()}
end
