defmodule Wardrik.Policies do
  @moduledoc """
  Saves policies while your app runs, so that a team can change what its agents may do without a
  new release of your app.

  A policy is a set of rules that decides which tool calls run, which wait for a person and which
  are refused. Save a policy under a name here, and use that name in an agent's definition, such
  as `policy: "coding"`. [Policies](https://hexdocs.pm/wardrik/policies.html) writes a first one.

  Use this module for the page of your app where a team edits its rules. Policies that never
  change can go in Wardrik's `:policies` option instead. The owner in each call is a user, a team
  or anything else that your app names. [Who may do what](https://hexdocs.pm/wardrik/access.html)
  introduces owners.

      Wardrik.Policies.put(scope, owner: "acme", name: "coding", policy: %{"ask" => ["shell/*"]})
      #=> {:ok, %Wardrik.PolicyEntry{owner: "acme", name: "coding", source: :runtime, ...}}

  No owner can save a policy with the same name as a policy in Wardrik's `:policies` option. Your
  resolver gives each agent the saved policies that it may use. When an agent uses another owner's
  policy, your authorizer decides whether to allow it, with the action `policy.use` on `{:policy,
  owner}`.
  """

  use Wardrik.Operations.Functions, prefix: "policies"
end
