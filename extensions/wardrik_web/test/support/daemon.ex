defmodule WardrikWeb.Test.Daemon do
  @moduledoc false
  @behaviour WardrikWeb.Deployment

  @impl true
  def owners(_scope, owners), do: owners

  @impl true
  def run(_scope, "agents.create", %{"name" => "taken"}, _owners),
    do: {:error, Wardrik.Error.new(:conflict, "acme has an agent called taken already.")}

  def run(_scope, "agents.create", input, _owners) do
    send(:create_test, {:created, input})
    {:ok, %{"id" => "agt_1", "name" => input["name"]}}
  end
end
