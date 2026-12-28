defmodule Wardrik.NotifyTargets do
  @moduledoc """
  Operations on the webhooks an owner keeps for their agents' notices.

      Wardrik.NotifyTargets.put(scope,
        owner: "acme",
        name: "ops",
        url: "https://hooks.acme.example/wardrik"
      )
      #=> {:ok, %Wardrik.NotifyTarget{owner: "acme", name: "ops", ...}}

  Your resolver gives each agent the targets it routes to. Routing to another owner's is
  `notify_target.use` on `{:notify_target, owner}`. Your authorizer decides whether to allow it.
  """

  use Wardrik.Operations.Functions, prefix: "notify_targets"
end
