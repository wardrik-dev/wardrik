defmodule WardrikDaemon.Web.Pages do
  @moduledoc """
  The daemon's own pages in the dashboard: ceilings, tokens and the
  configuration. The Secrets page has a panel that imports an `.env` file.
  """
  use WardrikWeb.Extension

  alias WardrikWeb.Page

  @impl WardrikWeb.Extension
  def pages,
    do: [
      %Page{path: "ceilings", label: "Ceilings", live: WardrikDaemon.Web.CeilingsLive},
      %Page{path: "tokens", label: "Tokens", live: WardrikDaemon.Web.TokensLive},
      %Page{path: "config", label: "Configuration", live: WardrikDaemon.Web.ConfigLive}
    ]

  @impl WardrikWeb.Extension
  def panels(:secrets), do: [WardrikDaemon.Web.EnvImport]
  def panels(_slot), do: []
end
