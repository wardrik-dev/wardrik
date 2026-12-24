---
title: Export telemetry
description: "Send the daemon's traces to any OpenTelemetry backend over OTLP, with the standard OTEL_* variables."
sidebar:
  order: 8.5
---

The daemon can send traces to any backend that accepts OpenTelemetry's OTLP protocol, such as an
OpenTelemetry Collector or a hosted observability service. Export is off until you name an
endpoint.

## Turn on export

Set the endpoint in `~/.config/wardrik/env`, then run `wardrik restart`:

```sh
OTEL_EXPORTER_OTLP_ENDPOINT=https://collector.example.com:4318
OTEL_EXPORTER_OTLP_HEADERS=authorization=Bearer abc123
OTEL_SERVICE_NAME=wardrik-production
```

The daemon exports traces when `OTEL_EXPORTER_OTLP_ENDPOINT` or
`OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` is set. If neither is set, the daemon doesn't start the
OpenTelemetry SDK and makes no export calls.

The daemon reads the other standard OpenTelemetry variables too. These are the ones you are most
likely to need:

| Variable | What it sets |
| --- | --- |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | The base URL. The daemon sends traces to its `/v1/traces` path. |
| `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` | The full URL for traces, if it isn't the base URL plus `/v1/traces`. |
| `OTEL_EXPORTER_OTLP_HEADERS` | Headers sent with each export, as `name=value` pairs separated by commas. |
| `OTEL_EXPORTER_OTLP_PROTOCOL` | `http/protobuf`, the default, or `grpc`. |
| `OTEL_SERVICE_NAME` | The service name on every span. The default is `wardrikd`. |
| `OTEL_RESOURCE_ATTRIBUTES` | More attributes on every span, such as `deployment.environment=production`. |
| `OTEL_TRACES_SAMPLER` and `OTEL_TRACES_SAMPLER_ARG` | Which traces are kept, for example `traceidratio` and `0.1` to keep one in ten. |
| `OTEL_SDK_DISABLED` | `true` turns export off even when an endpoint is set. |

## What the daemon exports

- An `invoke_agent` span for each turn an agent takes. A turn's steps are its child spans:
  `chat MODEL` for each model call and `execute_tool TOOL` for each tool call.
- A span for each HTTP request to the API and the dashboard.
- A span for each query to the store, when the store is Postgres. See [Storage](/run/storage/).

A turn's spans use the same trace ID and span IDs as the `traceparent` that the turn publishes in
its events, so a trace you find from an event is the trace in your backend.

The spans for turns and steps follow OpenTelemetry's conventions for generative AI. They carry the
agent's ID, the conversation, the model and its provider, the tool's name and call ID, the input
and output token counts, the person the agent acts for (`enduser.id`), and an `error.type` when a
step fails. HTTP spans carry request methods, routes, status codes and timings.

No span carries messages, prompts, responses, tool arguments or request bodies.

## Check that traces arrive

Save this OpenTelemetry Collector configuration as `collector.yaml`. It prints each span it
receives:

```yaml
receivers:
  otlp:
    protocols:
      http:
        endpoint: 0.0.0.0:4318
exporters:
  debug:
    verbosity: basic
service:
  pipelines:
    traces:
      receivers: [otlp]
      exporters: [debug]
```

Run the collector with that configuration:

```sh
docker run --rm -p 4318:4318 -v "$PWD/collector.yaml:/etc/otelcol/config.yaml" \
  otel/opentelemetry-collector:latest
```

Set `OTEL_EXPORTER_OTLP_ENDPOINT=http://localhost:4318`, run `wardrik restart`, then run
`wardrik status`. Within a few seconds, the collector prints a `Traces` line that counts the spans it
received.

## Limitations

- If the backend can't be reached, the daemon drops the spans it can't send and keeps running. A
  failure in the exporter never stops the daemon or its agents.
- The variables are read when the daemon starts. To change them, edit the env file and run
  `wardrik restart`.
