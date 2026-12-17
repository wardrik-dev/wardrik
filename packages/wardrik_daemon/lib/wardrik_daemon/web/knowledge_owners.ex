defmodule WardrikDaemon.Web.KnowledgeOwners do
  @moduledoc false
  @behaviour WardrikWeb.Knowledge

  alias WardrikDaemon.Web.Settings

  @impl true
  def owners(scope, _opts), do: WardrikDaemon.Settings.owners(Settings.daemon(), scope)
end
