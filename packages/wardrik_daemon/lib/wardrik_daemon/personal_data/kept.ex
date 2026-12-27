defmodule WardrikDaemon.PersonalData.Kept do
  @moduledoc """
  Something of a person's that erasure left in place: `:what` names it, and `:reason` says why and
  what to do about it.
  """

  @enforce_keys [:what, :reason]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{what: String.t(), reason: String.t()}
end
