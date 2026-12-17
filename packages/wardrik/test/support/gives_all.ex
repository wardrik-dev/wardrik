defmodule Wardrik.Test.GivesAll do
  @moduledoc "A resolver that gives every agent what the test set."
  @behaviour Wardrik.Resolver

  @impl Wardrik.Resolver
  def resolve(_request, given), do: {:ok, struct!(Wardrik.Resolved, given)}
end
