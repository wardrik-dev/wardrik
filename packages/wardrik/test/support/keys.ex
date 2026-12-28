defmodule Wardrik.Test.Keys do
  @moduledoc "A `Wardrik.Keys` that holds only `TOKEN`, for tests."

  @behaviour Wardrik.Keys

  @impl true
  def fetch(%Wardrik.Keys.Request{name: "TOKEN"}, _opts), do: {:ok, "s3cret-value"}
  def fetch(_request, _opts), do: {:error, :not_found}
end
