defmodule Wardrik.PolicyEntry do
  @moduledoc """
  A policy and its name, with its rules and the agents that use it.

  `Wardrik.Policies` lists and saves them. [Policies](https://hexdocs.pm/wardrik/policies.html)
  introduces policies.

    * `:owner` - your app's name for who keeps it, or `"deployment"`.
    * `:name` - the name that agents' definitions use, such as `policy: coding`.
    * `:source` - `:config` for a policy in Wardrik's configuration, `:runtime` for a saved policy.
    * `:policy` - its rules in the shape of a policy file.
    * `:agents` - the agents that use the policy, of those you may see, each as a map with
      `"id"` and `"name"`.
  """

  use Wardrik.Type,
    schema: ["policy_entry"],
    fields: [
      owner: "owner",
      name: "name",
      source: {"source", [:config, :runtime]},
      policy: "policy",
      agents: "agents"
    ]
end

defmodule Wardrik.PolicyCheck do
  @moduledoc """
  The result of checking a policy before an owner saves it under a name.

  `Wardrik.Policies.check/2` returns it. [Policies](https://hexdocs.pm/wardrik/policies.html)
  introduces policies.

    * `:valid` - `true` when saving the policy would succeed.
    * `:problem` - when `:valid` is `false`, why saving would fail and how to fix it.
  """

  use Wardrik.Type,
    schema: ["policy_check"],
    fields: [valid: "valid", problem: "problem"]
end
