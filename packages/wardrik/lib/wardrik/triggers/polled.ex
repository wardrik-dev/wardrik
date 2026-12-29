defmodule Wardrik.Triggers.Polled do
  @moduledoc """
  A trigger's source in the form `{module, opts}`, and the settings the source read from its key in
  the trigger. See `Wardrik.Triggers.Source`.

  [Triggers](triggers.md) introduces triggers and sources.
  """

  @enforce_keys [:source, :settings]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{source: {module(), keyword()}, settings: term()}
end
