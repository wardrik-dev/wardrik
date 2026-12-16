defmodule WardrikComputer.Test.Vault do
  @moduledoc false
  @behaviour Wardrik.Credentials
  @behaviour Wardrik.Keys

  @impl Wardrik.Credentials
  def resolve(request, answers), do: Map.fetch!(answers, request.name)

  @impl Wardrik.Keys
  def fetch(request, answers), do: Map.fetch!(answers, request.name)
end
