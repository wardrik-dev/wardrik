defmodule Wardrik.PolicyEntry do
  @moduledoc """
  A policy an owner keeps, which agents' definitions name.

    * `:owner` - who keeps it, as your app names them, or `"deployment"`.
    * `:name` - what agents' definitions name, as `policy: coding`.
    * `:source` - `:config` for one the deployment starts with, `:runtime` for one saved since.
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

    * `:valid` - `true` when saving it would succeed.
    * `:problem` - why it can't be saved, and how to fix it, when `:valid` is `false`.
  """

  use Wardrik.Type,
    schema: ["policy_check"],
    fields: [valid: "valid", problem: "problem"]
end
