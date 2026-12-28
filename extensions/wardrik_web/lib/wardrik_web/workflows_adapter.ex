defmodule WardrikWeb.WorkflowsAdapter do
  @moduledoc """
  Serves the Workflows page from a `WardrikWeb.Workflows` module that doesn't define
  `base_url/2`.

  `WardrikWeb.Router.wardrik_dashboard/2` checks the `:workflows` module once, when the router
  compiles:

    1. If the module defines `base_url/2`, the page calls the module directly.
    2. If the module doesn't define `base_url/2`, the page calls the module through this adapter.
       The adapter passes `owners/2` to the module and returns `""` from `base_url/2`, so the page
       shows each webhook's path without an address. The router logs one warning that names the
       module.

  A later 0.x release removes this adapter and requires `base_url/2`. Define `base_url/2` before
  then.
  """

  @behaviour WardrikWeb.Workflows

  require Logger

  @doc """
  Returns the `{module, opts}` tuple that the Workflows page calls. If `module` doesn't define
  `base_url/2`, the function logs a deprecation warning and returns this adapter around `source`.
  """
  @spec wrap({module(), WardrikWeb.Workflows.opts()}) :: {module(), term()}
  def wrap({module, _opts} = source) do
    if define_base_url?(module) do
      source
    else
      warn(module)
      {__MODULE__, source}
    end
  end

  @impl true
  def owners(scope, {module, opts}), do: module.owners(scope, opts)

  @impl true
  def base_url(_scope, _source), do: ""

  defp define_base_url?(module) do
    Code.ensure_compiled(module)
    function_exported?(module, :base_url, 2)
  end

  defp warn(module) do
    Logger.warning(
      "#{inspect(module)} doesn't define base_url/2, so the Workflows page shows each webhook's " <>
        "path without an address. Define base_url/2 to show the whole URL. A later 0.x release " <>
        "requires base_url/2. See WardrikWeb.Workflows."
    )
  end
end
