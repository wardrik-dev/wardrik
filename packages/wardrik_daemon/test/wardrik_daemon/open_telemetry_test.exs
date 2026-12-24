defmodule WardrikDaemon.OpenTelemetryTest do
  use ExUnit.Case, async: true

  alias WardrikDaemon.OpenTelemetry

  test "exports traces when the environment names an endpoint" do
    assert OpenTelemetry.exports_traces?(%{
             "OTEL_EXPORTER_OTLP_ENDPOINT" => "http://collector:4318"
           })

    assert OpenTelemetry.exports_traces?(%{
             "OTEL_EXPORTER_OTLP_TRACES_ENDPOINT" => "http://collector:4318/v1/traces"
           })
  end

  test "doesn't export without an endpoint, with an empty one, or with the SDK disabled" do
    refute OpenTelemetry.exports_traces?(%{})
    refute OpenTelemetry.exports_traces?(%{"OTEL_EXPORTER_OTLP_ENDPOINT" => ""})
    refute OpenTelemetry.exports_traces?(%{"OTEL_EXPORTER_OTLP_LOGS_ENDPOINT" => "http://c:4318"})

    refute OpenTelemetry.exports_traces?(%{
             "OTEL_EXPORTER_OTLP_ENDPOINT" => "http://collector:4318",
             "OTEL_SDK_DISABLED" => "true"
           })
  end

  test "leaves the SDK stopped without an endpoint" do
    refute OpenTelemetry.start(%{})
    refute List.keymember?(Application.started_applications(), :opentelemetry, 0)
  end
end
