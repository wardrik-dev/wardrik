defmodule WardrikDaemon.ModelGateway do
  @moduledoc """
  The gateway that the deployment's model calls go through. People can change its settings while it
  runs, so a gateway that restarts after a crash reads them again.
  """

  alias WardrikDaemon.Config

  @max_per_provider 64

  @type read :: (-> {:ok, {Config.t(), term(), term()}} | {:error, String.t()})

  @doc """
  Returns the child that runs the gateway.

    * `:name` - the gateway's name. Required.
    * `:read` - returns the configuration as it is now. Required.
    * `:config` - the configuration to use when `:read` returns an error. Required.
  """
  @spec child_spec(name: atom(), read: read(), config: Config.t()) :: Supervisor.child_spec()
  def child_spec(opts), do: %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}}

  @doc "Starts the gateway with the settings of the configuration as it is now."
  @spec start_link(name: atom(), read: read(), config: Config.t()) :: GenServer.on_start()
  def start_link(opts) do
    settings =
      opts[:read].()
      |> choose_config(opts[:config])
      |> limit_providers()

    WardrikGateway.start_link([name: opts[:name]] ++ settings)
  end

  @doc "Gives the running gateway the settings of `config`."
  @spec configure(atom(), Config.t()) :: :ok
  def configure(name, %Config{} = config) do
    settings = limit_providers(config)
    WardrikGateway.configure(name, settings)
  end

  defp choose_config({:ok, {now, _policies, _workflows}}, _started), do: now
  defp choose_config({:error, _why}, started), do: started

  defp limit_providers(%Config{gateway: gateway}),
    do: Keyword.merge([max_per_provider: @max_per_provider], gateway)
end
