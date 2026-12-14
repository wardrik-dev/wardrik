defmodule WardrikDaemon.Web.PolicyOwners do
  @moduledoc false
  @behaviour WardrikWeb.Policies

  alias WardrikDaemon.Web.Settings

  @impl true
  def owners(scope, _opts), do: WardrikDaemon.Settings.owners(Settings.daemon(), scope)
end
