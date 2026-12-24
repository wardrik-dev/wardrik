defmodule WardrikDaemon.OpenTelemetry do
  @moduledoc """
  Exports traces over OTLP when the environment names an endpoint.

  The daemon exports traces when `OTEL_EXPORTER_OTLP_ENDPOINT` or
  `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` is set and `OTEL_SDK_DISABLED` isn't `true`. The
  OpenTelemetry SDK then reads the other standard `OTEL_*` variables, such as
  `OTEL_EXPORTER_OTLP_HEADERS`, `OTEL_SERVICE_NAME` and `OTEL_RESOURCE_ATTRIBUTES`. Without an
  endpoint, the SDK doesn't start and the daemon makes no export calls.

  The traces cover agents' turns and their steps (see `WardrikDaemon.OpenTelemetry.Spans`), HTTP
  requests to the API and the dashboard, and the store's queries when the store is Postgres. The SDK runs as a temporary application, so a crash in it never stops the
  daemon.
  """

  @endpoints ["OTEL_EXPORTER_OTLP_ENDPOINT", "OTEL_EXPORTER_OTLP_TRACES_ENDPOINT"]

  @doc "Starts the SDK and the instrumentation if `env` names a traces endpoint. Returns whether it did."
  @spec start(%{String.t() => String.t()}) :: boolean()
  def start(env) do
    exporting = exports_traces?(env)
    if exporting, do: start_tracing()
    exporting
  end

  @doc "Returns whether `env` names a traces endpoint and leaves the SDK enabled."
  @spec exports_traces?(%{String.t() => String.t()}) :: boolean()
  def exports_traces?(env) do
    named = Enum.any?(@endpoints, &(Map.get(env, &1, "") != ""))
    named and env["OTEL_SDK_DISABLED"] != "true"
  end

  defp start_tracing do
    {:ok, _started} =
      Application.ensure_all_started([:opentelemetry_exporter, :opentelemetry], :temporary)

    OpentelemetryBandit.setup()
    OpentelemetryPhoenix.setup(adapter: :bandit)
    OpentelemetryEcto.setup([:wardrik, :store, :ecto, :repo])
    WardrikDaemon.OpenTelemetry.Spans.attach()
  end
end
