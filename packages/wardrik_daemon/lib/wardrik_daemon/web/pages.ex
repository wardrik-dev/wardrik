defmodule WardrikDaemon.Web.Pages do
  @moduledoc """
  The daemon's own pages in the dashboard: health, ceilings, tokens, settings and the
  configuration. The dashboard's settings pages read the daemon's servers, secrets, notify targets, OAuth apps and
  connections. The Secrets page has a panel that imports an `.env` file.
  """
  use WardrikWeb.Extension

  alias WardrikWeb.Page

  @impl WardrikWeb.Extension
  def pages,
    do: [
      %Page{path: "health", label: "Health", live: WardrikDaemon.Web.HealthLive},
      %Page{path: "ceilings", label: "Ceilings", live: WardrikDaemon.Web.CeilingsLive},
      %Page{path: "tokens", label: "Tokens", live: WardrikDaemon.Web.TokensLive},
      %Page{path: "settings", label: "Settings", live: WardrikDaemon.Web.SettingsLive},
      %Page{path: "config", label: "Configuration", live: WardrikDaemon.Web.ConfigLive}
    ]

  @impl WardrikWeb.Extension
  def panels(:secrets), do: [WardrikDaemon.Web.EnvImport]
  def panels(_slot), do: []
end
