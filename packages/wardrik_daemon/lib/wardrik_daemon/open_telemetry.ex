defmodule WardrikDaemon.OpenTelemetry do
  @moduledoc """
  Exports traces and logs over OTLP when the environment names an endpoint.

  The daemon exports each signal whose endpoint the environment sets, unless
  `OTEL_SDK_DISABLED` is `true`:

    * Traces, when `OTEL_EXPORTER_OTLP_ENDPOINT` or `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` is set.
      They cover agents' turns and their steps (see `WardrikDaemon.OpenTelemetry.Spans`), HTTP
      requests to the API and the dashboard, and the store's queries when the store is Postgres.
    * Logs, when `OTEL_EXPORTER_OTLP_ENDPOINT` or `OTEL_EXPORTER_OTLP_LOGS_ENDPOINT` is set. See
      `WardrikDaemon.OpenTelemetry.Logs`.

  The OpenTelemetry SDK reads the other standard `OTEL_*` variables, such as
  `OTEL_EXPORTER_OTLP_HEADERS`, `OTEL_SERVICE_NAME` and `OTEL_RESOURCE_ATTRIBUTES`. Without an
  endpoint, the SDK doesn't start and the daemon makes no export calls. The SDK runs as a
  temporary application, so a crash in it never stops the daemon.
  """

  @endpoints [
    traces: ["OTEL_EXPORTER_OTLP_ENDPOINT", "OTEL_EXPORTER_OTLP_TRACES_ENDPOINT"],
    logs: ["OTEL_EXPORTER_OTLP_ENDPOINT", "OTEL_EXPORTER_OTLP_LOGS_ENDPOINT"]
  ]

  @type signal() :: :traces | :logs

  @doc "Starts the SDK and exports each signal that `env` names an endpoint for. Returns those signals."
  @spec start(%{String.t() => String.t()}) :: [signal()]
  def start(env) do
    signals = signals(env)
    start_sdk(signals, env)
    Enum.each(signals, &attach/1)
    signals
  end

  @doc "Returns the signals that `env` names an endpoint for, or none if `env` disables the SDK."
  @spec signals(%{String.t() => String.t()}) :: [signal()]
  def signals(%{"OTEL_SDK_DISABLED" => "true"}), do: []

  def signals(env) do
    for {signal, names} <- @endpoints, Enum.any?(names, &(Map.get(env, &1, "") != "")), do: signal
  end

  defp start_sdk([], _env), do: :ok

  defp start_sdk(signals, env) do
    turn_off_traces(signals, env)
    apps = [:opentelemetry_exporter, :opentelemetry, :opentelemetry_experimental]
    {:ok, _started} = Application.ensure_all_started(apps, :temporary)
  end

  defp turn_off_traces(signals, env) do
    if :traces not in signals and not Map.has_key?(env, "OTEL_TRACES_EXPORTER"),
      do: System.put_env("OTEL_TRACES_EXPORTER", "none")
  end

  defp attach(:traces) do
    OpentelemetryBandit.setup()
    OpentelemetryPhoenix.setup(adapter: :bandit)
    OpentelemetryEcto.setup([:wardrik, :store, :ecto, :repo])
    WardrikDaemon.OpenTelemetry.Spans.attach()
  end

  defp attach(:logs), do: WardrikDaemon.OpenTelemetry.Logs.attach()
end
