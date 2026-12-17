defmodule WardrikWeb.Deployment do
  @moduledoc """
  Runs the operations of the Health and Settings pages, which show and change one Wardrik daemon.

  The [daemon](https://wardrik.tech) turns these pages on for its own dashboard. Turn them on in your
  app when its dashboard shows a daemon:

      wardrik_dashboard "/wardrik",
        resolver: {MyAppWeb.WardrikResolver, []},
        deployment: {MyApp.WardrikDeployment, []}

  The pages run `health.check`, `config.read` and `config.save`, which the daemon serves over HTTP.
  They run Wardrik's own operations, such as `secrets.put`, in the person's scope.

  ## Example

      defmodule MyApp.WardrikDeployment do
        @behaviour WardrikWeb.Deployment

        @impl true
        def run(scope, "health.check", _input, _opts), do: MyApp.Daemon.get(scope, "/v1/health")
        def run(scope, "config.read", _input, _opts), do: MyApp.Daemon.get(scope, "/v1/config")
        def run(scope, "config.save", input, _opts), do: MyApp.Daemon.put(scope, "/v1/config", input)
      end
  """

  @doc """
  Runs the daemon's operation `id` with `input` for the person in `scope`, and returns its output.

  The page shows the message of an error. Check in each call that the person may run the operation.
  """
  @callback run(Wardrik.Scope.t(), id :: String.t(), input :: map(), opts :: term()) ::
              {:ok, map()} | {:error, Wardrik.Error.t()}

  @doc "Runs the daemon's operation `id` through the module that the dashboard's `:deployment` names."
  @spec run(WardrikWeb.Dashboard.t(), Wardrik.Scope.t(), String.t(), map()) ::
          {:ok, map()} | {:error, Wardrik.Error.t()}
  def run(%WardrikWeb.Dashboard{deployment: {module, opts}}, scope, id, input),
    do: module.run(scope, id, input, opts)
end
