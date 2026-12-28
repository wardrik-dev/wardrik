---
title: Export telemetry
description: "Send the daemon's traces and logs to any OpenTelemetry backend over OTLP, with the standard OTEL_* variables."
sidebar:
  order: 8.5
---

The daemon can send traces and logs to any backend that accepts OpenTelemetry's OTLP protocol, such
as an OpenTelemetry Collector or a hosted observability service. Export is off until you name an
endpoint.

## Turn on export

Set the endpoint in `~/.config/wardrik/env`, then run `wardrik restart`:

```sh
OTEL_EXPORTER_OTLP_ENDPOINT=https://collector.example.com:4318
OTEL_EXPORTER_OTLP_HEADERS=authorization=Bearer abc123
OTEL_SERVICE_NAME=wardrik-production
```

The daemon exports each signal whose endpoint is set:

- Traces, when `OTEL_EXPORTER_OTLP_ENDPOINT` or `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` is set.
- Logs, when `OTEL_EXPORTER_OTLP_ENDPOINT` or `OTEL_EXPORTER_OTLP_LOGS_ENDPOINT` is set.

`OTEL_EXPORTER_OTLP_ENDPOINT` turns on both. If no endpoint is set, the daemon doesn't start the
OpenTelemetry SDK and makes no export calls.

The daemon reads the other standard OpenTelemetry variables too. These are the ones you are most
likely to need:

| Variable | What it sets |
| --- | --- |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | The base URL. The daemon sends traces to its `/v1/traces` path and logs to its `/v1/logs` path. |
| `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` | The full URL for traces, if it isn't the base URL plus `/v1/traces`. Set it alone to export only traces. |
| `OTEL_EXPORTER_OTLP_LOGS_ENDPOINT` | The full URL for logs, if it isn't the base URL plus `/v1/logs`. Set it alone to export only logs. |
| `OTEL_EXPORTER_OTLP_HEADERS` | Headers sent with each export, written as `name=value` pairs separated by commas. `OTEL_EXPORTER_OTLP_TRACES_HEADERS` and `OTEL_EXPORTER_OTLP_LOGS_HEADERS` set headers for one signal. |
| `OTEL_EXPORTER_OTLP_PROTOCOL` | `http/protobuf`, the default, or `grpc`. |
| `OTEL_SERVICE_NAME` | The service name on every span and log record. The default is `wardrikd`. |
| `OTEL_RESOURCE_ATTRIBUTES` | More attributes on every span and log record, such as `deployment.environment=production`. |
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

## Logs

The daemon exports every log line that it writes to its own log, at `info` level and above. See
[Troubleshooting](/run/troubleshooting/) for where that log is. Each log record carries the line's
metadata as attributes, such as the module and process that wrote it.

When a process crashes, its log record also carries OpenTelemetry's exception attributes, so a
backend can group crashes by their cause:

| Attribute | Value |
| --- | --- |
| `exception.type` | The exception's module, such as `ArgumentError`. For a value thrown, `throw`. For a process that exited, `exit`. |
| `exception.message` | The exception's message, the value thrown, or the exit reason. |
| `exception.stacktrace` | The stack trace. |

A log line can contain whatever the code that wrote it included, such as an error a model provider
returned. Treat exported logs with the same care as the daemon's log file.

## Check that traces arrive

Save this OpenTelemetry Collector configuration as `collector.yaml`. It prints a summary of the
spans and log records it receives:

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
    logs:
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
received, and a `Logs` line that counts the log records.

## Limitations

- If the backend can't be reached, the daemon drops the spans and log records it can't send and keeps
  running. A failure in the exporter never stops the daemon or its agents.
- The variables are read when the daemon starts. To change them, edit the env file and run
  `wardrik restart`.
- Log export uses the OpenTelemetry SDK's logs support, which is still marked experimental. The
  log record format can change in a later release.
- The daemon doesn't export metrics yet.
