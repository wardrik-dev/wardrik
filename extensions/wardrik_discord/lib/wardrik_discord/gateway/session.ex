defmodule WardrikDiscord.Gateway.Session do
  @moduledoc """
  A gateway session that can be resumed: its ID, the URL to resume it at, and the sequence number
  of the last event it took. Discord sends a resumed session the events it missed.
  """

  @enforce_keys [:id, :url]
  defstruct [:id, :url, sequence: nil]

  @type t() :: %__MODULE__{id: String.t(), url: String.t(), sequence: integer() | nil}
end
