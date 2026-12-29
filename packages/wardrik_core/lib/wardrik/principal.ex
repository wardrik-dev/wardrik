defmodule Wardrik.Principal do
  @moduledoc """
  A user of your app, or a service, that an agent or an operation acts for. It holds the user's ID
  and anything else about the user that your own code needs, such as their team.

      %Wardrik.Principal{id: "user:maria", attributes: %{team: "billing"}}

    * The agent's own comes from `WardrikCore.start_agent/2`'s `:principal`.
    * A message's sender comes from `WardrikCore.ask/3`. The turn acts for them.
    * `id` and `attributes` are your app's. Wardrik never reads them.
  """

  @enforce_keys [:id]
  defstruct [:id, attributes: %{}]

  @type t() :: %__MODULE__{id: String.t(), attributes: map()}
end
