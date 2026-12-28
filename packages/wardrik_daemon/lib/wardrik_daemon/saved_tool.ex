defmodule WardrikDaemon.SavedTool do
  @moduledoc """
  A tool that an owner saved, such as a computer or an API, in the shape that the store keeps.

  `fields` holds what the owner entered in the operation `<kind>.put`. `references` gives
  each credential that `fields` names the reference that the daemon found for it when the tool was
  saved, by the credential's name.
  """

  @enforce_keys [:owner, :name, :fields, :references]
  defstruct [:owner, :name, :fields, :references]

  @typedoc "A tool that an owner saved."
  @type t() :: %__MODULE__{
          owner: String.t(),
          name: String.t(),
          fields: map(),
          references: %{String.t() => String.t()}
        }
end
