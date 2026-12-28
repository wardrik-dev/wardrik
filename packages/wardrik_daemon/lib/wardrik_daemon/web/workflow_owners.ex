defmodule WardrikDaemon.Web.WorkflowOwners do
  @moduledoc false
  @behaviour WardrikWeb.Workflows

  alias WardrikDaemon.Config
  alias WardrikDaemon.Web.Settings

  @impl true
  def owners(scope, _opts), do: WardrikDaemon.Settings.owners(Settings.daemon(), scope)

  @impl true
  def base_url(_scope, _opts) do
    %{config: config} = Settings.daemon()
    Config.base_url(config)
  end
end
