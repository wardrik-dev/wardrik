defmodule WardrikDaemon.Web.SuggestionOwners do
  @moduledoc false
  @behaviour WardrikWeb.Suggestions

  alias WardrikDaemon.Web.Settings

  @impl true
  def owners(scope, _opts), do: WardrikDaemon.Settings.owners(Settings.daemon(), scope)
end
