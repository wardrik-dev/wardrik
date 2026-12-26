defmodule WardrikDaemon.OpenTelemetry.SpansTest do
  use ExUnit.Case, async: false

  alias WardrikDaemon.OpenTelemetry.IDs
  alias WardrikDaemon.OpenTelemetry.Spans

  require Record

  Record.defrecordp(:span, Record.extract(:span, from_lib: "opentelemetry/include/otel_span.hrl"))

  setup_all do
    {:ok, _started} = Application.ensure_all_started([:opentelemetry_exporter, :opentelemetry])
    on_exit(fn -> Application.stop(:opentelemetry) end)
  end

  setup do
    :otel_simple_processor.set_exporter(:otel_exporter_pid, self())
    Spans.attach()
    on_exit(fn -> :telemetry.detach(Spans) end)
  end

  test "exports a turn and its steps with the turn's trace and span IDs" do
    turn = WardrikCore.Span.root()
    generate = WardrikCore.Span.child(turn)
    tool = WardrikCore.Span.child(turn)
    call = %Wardrik.ToolCall{id: "call_1", name: "search", arguments: %{"query" => "secret"}}
    ids = %{agent_id: "assistant", conversation: "main"}

    :telemetry.execute(
      [:wardrik_core, :step, :stop],
      %{duration: 1_000, input_tokens: 120, output_tokens: 30},
      Map.merge(ids, %{
        span: generate,
        step: :generate,
        model: "anthropic:claude",
        called_model: "openai:gpt",
        status: :ok
      })
    )

    :telemetry.execute(
      [:wardrik_core, :step, :stop],
      %{duration: 1_000},
      Map.merge(ids, %{span: tool, step: {:tool_call, call}, status: :error, reason: :timeout})
    )

    :telemetry.execute(
      [:wardrik_core, :turn, :stop],
      %{duration: 5_000},
      Map.merge(ids, %{span: turn, kind: :message, outcome: :ok, messages: []})
    )

    assert_receive {:span, span(name: "chat claude") = chat}
    assert_receive {:span, span(name: "execute_tool search") = executed}
    assert_receive {:span, span(name: "invoke_agent") = invoked}

    assert span(invoked, :trace_id) == IDs.decode(turn.trace)
    assert span(invoked, :span_id) == IDs.decode(turn.id)
    assert span(invoked, :parent_span_id) == :undefined
    assert span(chat, :span_id) == IDs.decode(generate.id)
    assert span(chat, :parent_span_id) == IDs.decode(turn.id)
    assert span(executed, :trace_id) == IDs.decode(turn.trace)

    chat_attributes =
      chat
      |> span(:attributes)
      |> :otel_attributes.map()

    assert chat_attributes["gen_ai.request.model"] == "claude"
    assert chat_attributes["gen_ai.response.model"] == "gpt"
    assert chat_attributes["gen_ai.provider.name"] == "openai"
    assert chat_attributes["gen_ai.usage.input_tokens"] == 120
    assert chat_attributes["gen_ai.agent.id"] == "assistant"

    tool_attributes =
      executed
      |> span(:attributes)
      |> :otel_attributes.map()

    assert tool_attributes["gen_ai.tool.call.id"] == "call_1"
    assert tool_attributes["error.type"] == "timeout"
    refute inspect(tool_attributes) =~ "secret"
  end

  test "gives other spans random IDs" do
    tracer = :opentelemetry.get_application_tracer(__MODULE__)
    request = :otel_tracer.start_span(:otel_ctx.new(), tracer, "GET /v1/health", %{})
    :otel_span.end_span(request)

    assert_receive {:span, span(name: "GET /v1/health", span_id: id)}
    assert is_integer(id)
  end
end
