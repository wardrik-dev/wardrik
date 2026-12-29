defmodule Wardrik.Policies do
  @moduledoc """
  Operations on the policies an owner keeps, which their agents' definitions name.

  A policy decides which tool calls run, wait for a person or are refused.
  [Policies](https://hexdocs.pm/wardrik/policies.html) introduces them. An owner is a user, a team
  or anything else that your app names: see [Who may do
  what](https://hexdocs.pm/wardrik/access.html).

      Wardrik.Policies.put(scope, owner: "acme", name: "coding", policy: %{"ask" => ["shell/*"]})
      #=> {:ok, %Wardrik.PolicyEntry{owner: "acme", name: "coding", source: :runtime, ...}}

  No owner can save a policy with the same name as a policy in Wardrik's `:policies` option. Your
  resolver gives each agent the saved policies it may use. Using another owner's policy is
  `policy.use` on `{:policy, owner}`, which your authorizer decides.
  """

  use Wardrik.Operations.Functions, prefix: "policies"
end
