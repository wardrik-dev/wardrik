defmodule WardrikWeb.Owners do
  @moduledoc false

  @doc """
  Counts each owner's items with `list`, which lists one owner's items. An owner whose items can't
  be listed has no count. With one owner or none, there's no menu to show counts in, so it counts
  nothing.
  """
  @spec count([String.t()], (String.t() -> {:ok, list()} | {:error, term()})) :: %{
          String.t() => non_neg_integer()
        }
  def count([], _list), do: %{}
  def count([_owner], _list), do: %{}

  def count(owners, list) do
    for owner <- owners, {:ok, items} <- [list.(owner)], into: %{}, do: {owner, length(items)}
  end
end
