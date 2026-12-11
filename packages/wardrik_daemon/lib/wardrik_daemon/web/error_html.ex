defmodule WardrikDaemon.Web.ErrorHTML do
  @moduledoc false

  @doc "Renders an error page as its status message, such as `Not Found` for `404.html`."
  @spec render(String.t(), map()) :: String.t()
  def render(template, _assigns), do: Phoenix.Controller.status_message_from_template(template)
end
