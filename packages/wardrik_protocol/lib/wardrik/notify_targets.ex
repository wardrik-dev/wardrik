defmodule Wardrik.NotifyTargets do
  @moduledoc """
  Operations on the webhooks an owner keeps for their agents' notices.

  A notice tells people that an agent finished, failed or waits: see `Wardrik.Notice`. An owner is
  a user, a team or anything else that your app names: see [Who may do
  what](https://hexdocs.pm/wardrik/access.html).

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
