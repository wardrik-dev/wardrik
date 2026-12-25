defmodule Wardrik.Operations.Failures do
  @moduledoc false

  alias Wardrik.Error
  alias Wardrik.FailureStore

  @timeout :timer.seconds(5)

  @doc """
  Returns the failure kept as `"key"`: from this node's `Wardrik.FailureStore`, or else from the
  first other node that kept it.
  """
  @spec get(Wardrik.Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def get(%Wardrik.Scope{wardrik: wardrik}, %{"key" => key}) do
    case find(wardrik.name, key) do
      {:ok, failure} ->
        {:ok, failure}

      :error ->
        {:error,
         Error.new(
           :not_found,
           "There's no failure #{key}. A failure is kept for an hour, and a restart forgets it."
         )}
    end
  end

  defp find(instance, key) do
    case FailureStore.fetch(instance, key) do
      {:ok, failure} -> {:ok, failure}
      :error -> find_elsewhere(instance, key)
    end
  end

  defp find_elsewhere(instance, key) do
    Node.list()
    |> :erpc.multicall(FailureStore, :fetch, [instance, key], @timeout)
    |> Enum.find_value(:error, fn
      {:ok, {:ok, failure}} -> {:ok, failure}
      _missing -> nil
    end)
  end
end
