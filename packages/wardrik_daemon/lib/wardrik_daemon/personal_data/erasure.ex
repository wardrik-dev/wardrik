defmodule WardrikDaemon.PersonalData.Erasure do
  @moduledoc """
  What erasing a person removed and what it left. `:removed` is a
  `WardrikDaemon.PersonalData.Inventory`, and `:kept` lists `WardrikDaemon.PersonalData.Kept`.
  """

  alias WardrikDaemon.PersonalData.Inventory
  alias WardrikDaemon.PersonalData.Kept

  @enforce_keys [:person, :removed, :kept]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{person: String.t(), removed: Inventory.t(), kept: [Kept.t()]}

  @doc "Returns the erasure as the HTTP API answers it."
  @spec json(t()) :: map()
  def json(%__MODULE__{} = erasure) do
    %{
      "person" => erasure.person,
      "removed" => Inventory.count(erasure.removed),
      "kept" => Enum.map(erasure.kept, &%{"what" => &1.what, "reason" => &1.reason})
    }
  end
end
