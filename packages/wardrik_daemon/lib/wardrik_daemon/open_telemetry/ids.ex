defmodule WardrikDaemon.OpenTelemetry.IDs do
  @moduledoc """
  Gives the OpenTelemetry SDK the trace and span IDs that agents already use.

  An agent's turn and steps carry a `WardrikCore.Span`, and `WardrikCore.Span.traceparent/1`
  publishes it. `WardrikDaemon.OpenTelemetry.Spans` calls `use/1` just before it starts the
  span for a turn or a step, so the exported span has the same IDs as the published
  `traceparent`. Every other span, such as an HTTP request's, gets random IDs.
  """

  @behaviour :otel_id_generator

  @doc "Makes the next span that this process starts take `span`'s trace and span IDs."
  @spec use(WardrikCore.Span.t()) :: :ok
  def use(%WardrikCore.Span{} = span) do
    Process.put(__MODULE__, {decode(span.trace), decode(span.id)})
    :ok
  end

  @doc "Decodes a hex trace or span ID to the integer the SDK uses."
  @spec decode(String.t()) :: non_neg_integer()
  def decode(hex), do: String.to_integer(hex, 16)

  @impl :otel_id_generator
  def generate_trace_id do
    case Process.get(__MODULE__) do
      {trace, _span} -> trace
      nil -> :otel_id_generator.generate_trace_id()
    end
  end

  @impl :otel_id_generator
  def generate_span_id do
    case Process.delete(__MODULE__) do
      {_trace, span} -> span
      nil -> :otel_id_generator.generate_span_id()
    end
  end
end
