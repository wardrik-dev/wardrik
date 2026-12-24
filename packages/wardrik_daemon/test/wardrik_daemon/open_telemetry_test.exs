defmodule WardrikDaemon.OpenTelemetryTest do
  use ExUnit.Case, async: true

  alias WardrikDaemon.OpenTelemetry

  test "exports traces and logs when the environment names the common endpoint" do
    assert OpenTelemetry.signals(%{"OTEL_EXPORTER_OTLP_ENDPOINT" => "http://collector:4318"}) ==
             [:traces, :logs]
  end

  test "exports only the signal whose own endpoint is set" do
    traces = %{"OTEL_EXPORTER_OTLP_TRACES_ENDPOINT" => "http://collector:4318/v1/traces"}
    logs = %{"OTEL_EXPORTER_OTLP_LOGS_ENDPOINT" => "http://collector:4318/v1/logs"}

    assert OpenTelemetry.signals(traces) == [:traces]
    assert OpenTelemetry.signals(logs) == [:logs]
  end

  test "exports nothing without an endpoint, with an empty one, or with the SDK disabled" do
    assert OpenTelemetry.signals(%{}) == []
    assert OpenTelemetry.signals(%{"OTEL_EXPORTER_OTLP_ENDPOINT" => ""}) == []

    assert OpenTelemetry.signals(%{
             "OTEL_EXPORTER_OTLP_ENDPOINT" => "http://collector:4318",
             "OTEL_SDK_DISABLED" => "true"
           }) == []
  end

  test "leaves the SDK stopped without an endpoint" do
    assert OpenTelemetry.start(%{}) == []
    refute List.keymember?(Application.started_applications(), :opentelemetry, 0)
  end
end
