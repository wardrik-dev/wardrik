defmodule WardrikWeb.SecretChecks do
  @moduledoc """
  Reads, for the Workflows page, whether each secret that a workflow reads is found for the
  principal that needs it, from `workflows.secrets`.

  For each secret that isn't found, it also lists the owners that hold a secret of that name, among
  the owners the page shows, so the page can say where the secret is saved instead. It reads
  only names, with `secrets.list`, never values.
  """

  @doc """
  Returns the checks of the owner's workflow `name`. Each check is the map that
  `workflows.secrets` returns, with `"held_by"`: the owners in `owners` that hold a secret of that
  name, for a secret that isn't found, or `[]`.
  """
  @spec check(Wardrik.Scope.t(), String.t(), String.t(), [String.t()]) :: [map()]
  def check(scope, owner, name, owners) do
    case Wardrik.Scope.run(scope, "workflows.secrets", %{"owner" => owner, "name" => name}) do
      {:ok, %{"secrets" => checks}} -> add_holders(checks, scope, owners)
      {:error, _error} -> []
    end
  end

  defp add_holders(checks, scope, owners) do
    held = if Enum.all?(checks, & &1["found"]), do: %{}, else: list_held(scope, owners)
    Enum.map(checks, &Map.put(&1, "held_by", find_holders(&1, held)))
  end

  defp find_holders(%{"found" => true}, _held), do: []

  defp find_holders(%{"name" => name}, held),
    do: for({owner, names} <- held, name in names, do: owner)

  defp list_held(scope, owners) do
    for owner <- owners,
        {:ok, %{"secrets" => secrets}} <- [read_secrets(scope, owner)],
        into: %{},
        do: {owner, Enum.map(secrets, & &1["name"])}
  end

  defp read_secrets(scope, owner),
    do: Wardrik.Scope.run(scope, "secrets.list", %{"owner" => owner})
end
