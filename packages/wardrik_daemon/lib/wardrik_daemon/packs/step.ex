defmodule WardrikDaemon.Packs.Step do
  @moduledoc """
  One operation that installing a pack runs: its ID, the name of what it saves, and its input.

      %WardrikDaemon.Packs.Step{
        operation: "policies.put",
        name: "release-watch",
        input: %{"owner" => "acme", "name" => "release-watch", "policy" => %{}}
      }
  """

  @enforce_keys [:operation, :name, :input]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{operation: String.t(), name: String.t(), input: map()}

  @doc "Returns the step as JSON: its operation and the name of what it saves."
  @spec label(t()) :: map()
  def label(%__MODULE__{operation: operation, name: name}),
    do: %{"operation" => operation, "name" => name}

  @doc "Returns the step in words, such as `policies.put release-watch`."
  @spec describe(t()) :: String.t()
  def describe(%__MODULE__{operation: operation, name: name}), do: "#{operation} #{name}"
end
