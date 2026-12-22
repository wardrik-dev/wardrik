defmodule WardrikDaemon.Web.WorkflowOwners do
  @moduledoc false
  @behaviour WardrikWeb.Workflows

  alias WardrikDaemon.Web.Settings

  @impl true
  def owners(scope, _opts), do: WardrikDaemon.Settings.owners(Settings.daemon(), scope)
end
