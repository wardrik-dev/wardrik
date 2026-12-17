defmodule WardrikDaemon.Web.Deployment do
  @moduledoc false

  # Runs the operations of the dashboard's Health and Settings pages in this daemon.

  @behaviour WardrikWeb.Deployment

  alias WardrikDaemon.Operations
  alias WardrikDaemon.Web.Settings

  @impl true
  def run(scope, id, input, _opts) do
    Settings.daemon()
    |> Operations.new(scope)
    |> Operations.run(id, input)
  end
end
