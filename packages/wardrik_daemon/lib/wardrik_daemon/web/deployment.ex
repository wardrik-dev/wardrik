defmodule WardrikDaemon.Web.Deployment do
  @moduledoc false

  # Runs the operations of the dashboard's Health and Settings pages in this daemon, and creates
  # the agents that people define on it.

  @behaviour WardrikWeb.Deployment

  alias WardrikDaemon.Operations
  alias WardrikDaemon.Web.Settings

  @impl true
  def run(scope, id, input, _opts) do
    Settings.daemon()
    |> Operations.new(scope)
    |> Operations.run(id, input)
  end

  @impl true
  def owners(scope, _opts) do
    Settings.daemon()
    |> WardrikDaemon.Settings.owners(scope)
    |> List.delete("deployment")
  end
end
