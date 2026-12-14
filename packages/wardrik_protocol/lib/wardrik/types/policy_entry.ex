defmodule Wardrik.PolicyEntry do
  @moduledoc """
  A policy an owner keeps, which agents' definitions name.

    * `:owner` - who keeps it, as your app names them, or `"deployment"`.
    * `:name` - the name that agents' definitions use, as in `policy: coding`.
    * `:source` - `:config` for a policy in Wardrik's configuration, `:runtime` for a saved policy.
    * `:policy` - its rules, as a policy file holds them.
  """

  use Wardrik.Type,
    schema: ["policy_entry"],
    fields: [
      owner: "owner",
      name: "name",
      source: {"source", [:config, :runtime]},
      policy: "policy"
    ]
end

defmodule Wardrik.PolicyCheck do
  @moduledoc """
  Whether an owner may save a policy under its name.

    * `:valid` - `true` when saving the policy would succeed.
    * `:problem` - when `:valid` is `false`, why saving would fail and how to fix it.
  """

  use Wardrik.Type,
    schema: ["policy_check"],
    fields: [valid: "valid", problem: "problem"]
end
