defmodule WardrikDaemon.Application do
  @moduledoc false

  use Application

  @impl Application
  def start(_type, _args) do
    env = System.get_env()
    children = [WardrikDaemon.ULID | serve(env)]
    Supervisor.start_link(children, strategy: :one_for_one, name: WardrikDaemon.Supervisor)
  end

  defp serve(%{"WARDRIK_SERVE" => "1"} = env) do
    WardrikDaemon.OpenTelemetry.start(env)
    [{WardrikDaemon.Server, env: env}]
  end

  defp serve(_env), do: []
end
