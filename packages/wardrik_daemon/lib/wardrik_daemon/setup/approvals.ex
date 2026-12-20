defmodule WardrikDaemon.Setup.Approvals do
  @moduledoc """
  How much agents do without asking a person. `wardrik init` asks as it writes a first
  `config.yaml`, and writes the answer as `defaults.policy`. Each answer names one of the
  policies that `WardrikDaemon.Policies` builds in, which says what each allows. Without a
  terminal, the answer is `balanced` unless `--set approvals=NAME` gives another.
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
