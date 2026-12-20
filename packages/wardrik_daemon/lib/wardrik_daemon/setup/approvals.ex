defmodule WardrikDaemon.Setup.Approvals do
  @moduledoc """
  How much agents do without asking a person. `wardrik init` asks as it writes a first
  `config.yaml`, and writes the answer as `defaults.policy`. Each answer names a policy that is
  built in. See `WardrikDaemon.Policies`.

    * `careful` - every call of a gated tool asks: making a worker, sending mail, pushing code.
    * `balanced` - the assistant makes, changes and asks its own workers freely, even after
      reading mail or the web. Gated tools that act outside Wardrik ask. Deleting is refused, and
      removing an agent, its history, a policy, a price or a connection asks.
    * `hands-off` - every call runs, even after reading mail or the web, except deleting, which is
      refused, and removing an agent, its history, a policy, a price or a connection, which asks.

  Each keeps a budget of 2,000,000 tokens a day per agent. Without a terminal, the answer is
  `balanced` unless `--set approvals=NAME` gives another.
  """

  alias WardrikDaemon.Setup.Choice

  @doc "Returns the question `wardrik init` asks."
  @spec question() :: Choice.t()
  def question,
    do: %Choice{
      key: "approvals",
      label: "How much should agents do without asking you?",
      default: "balanced",
      options: [
        {"balanced",
         "Balanced: the assistant makes and runs its workers freely; sending, posting and " <>
           "pushing ask you"},
        {"careful", "Careful: every change asks you, such as making a worker or sending mail"},
        {"hands-off",
         "Hands-off: everything runs without asking, even after reading mail or the web, " <>
           "except deleting"}
      ]
    }
end
