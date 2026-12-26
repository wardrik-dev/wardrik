defmodule WardrikDaemon.OpenTelemetry.Spans do
  @moduledoc """
  Exports a span for each turn and each step of an agent's turn.

  A turn is an `invoke_agent` span. Its steps are its children: `chat MODEL` for a model call,
  `execute_tool TOOL` for a tool call, and the step's own name for other steps. The spans take
  the IDs of the turn's `WardrikCore.Span`, so they match the `traceparent` that the turn
  publishes. See `WardrikDaemon.OpenTelemetry.IDs`.

  The spans carry IDs and metadata only: the agent, the conversation, the model, the tool, the
  token counts, the person the agent acts for, and the kind of error. They never carry messages,
  prompts, responses or tool arguments.
  """

  alias WardrikDaemon.OpenTelemetry.IDs

  @events [
    [:wardrik_core, :turn, :stop],
    [:wardrik_core, :step, :stop],
    [:wardrik_core, :step, :exception]
  ]

  @doc "Attaches the handler that exports the spans."
  @spec attach() :: :ok
  def attach do
    :ok = :telemetry.attach_many(__MODULE__, @events, &__MODULE__.handle_event/4, nil)
  end

  @doc false
  @spec handle_event([atom()], map(), map(), nil) :: :ok
  def handle_event([:wardrik_core, kind, outcome], measurements, metadata, nil) do
    ending = :opentelemetry.timestamp()
    starting = ending - measurements.duration
    tracer = :opentelemetry.get_application_tracer(__MODULE__)
    parent = parent_context(metadata.span)
    :ok = IDs.use(metadata.span)

    opts = %{
      start_time: starting,
      kind: :internal,
      attributes: attributes(kind, measurements, metadata)
    }

    span = :otel_tracer.start_span(parent, tracer, name(kind, metadata), opts)
    mark_status(span, error_type(outcome, metadata))
    :otel_span.end_span(span, ending)
    :ok
  end

  defp parent_context(%WardrikCore.Span{parent: nil}), do: :otel_ctx.new()

  defp parent_context(%WardrikCore.Span{} = span) do
    trace = IDs.decode(span.trace)
    parent = IDs.decode(span.parent)
    remote = :otel_tracer.from_remote_span(trace, parent, 1)
    context = :otel_ctx.new()
    :otel_tracer.set_current_span(context, remote)
  end

  defp name(:turn, _metadata), do: "invoke_agent"
  defp name(:step, %{step: :generate, model: model}), do: "chat #{model_id(model)}"
  defp name(:step, %{step: {:tool_call, call}}), do: "execute_tool #{call.name}"
  defp name(:step, %{step: {:step, step}}), do: step
  defp name(:step, %{step: {:evaluate, model}}), do: "evaluate #{model}"
  defp name(:step, %{step: step}), do: to_string(step)

  defp attributes(kind, measurements, metadata) do
    %{
      "gen_ai.agent.id" => metadata.agent_id,
      "gen_ai.conversation.id" => metadata[:conversation]
    }
    |> Map.merge(step_attributes(kind, metadata))
    |> Map.merge(usage(measurements))
    |> Map.merge(person(metadata))
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
  end

  defp step_attributes(:turn, metadata),
    do: %{
      "gen_ai.operation.name" => "invoke_agent",
      "wardrik.turn.outcome" => to_string(metadata[:outcome])
    }

  defp step_attributes(:step, %{step: :generate, model: model} = metadata) do
    called = Map.get(metadata, :called_model, model)

    %{
      "gen_ai.operation.name" => "chat",
      "gen_ai.request.model" => model_id(model),
      "gen_ai.response.model" => model_id(called),
      "gen_ai.provider.name" => model_provider(called)
    }
  end

  defp step_attributes(:step, %{step: {:tool_call, call}}),
    do: %{
      "gen_ai.operation.name" => "execute_tool",
      "gen_ai.tool.name" => call.name,
      "gen_ai.tool.call.id" => call.id
    }

  defp step_attributes(:step, _metadata), do: %{}

  defp usage(measurements) do
    %{
      "gen_ai.usage.input_tokens" => measurements[:input_tokens],
      "gen_ai.usage.output_tokens" => measurements[:output_tokens]
    }
  end

  defp person(%{attributes: %{"enduser.id" => id}}), do: %{"enduser.id" => id}
  defp person(_metadata), do: %{}

  defp model_id(%LLMDB.Model{id: id}), do: id

  defp model_id(spec) do
    {_provider, id} = split_spec(spec)
    id
  end

  defp model_provider(%LLMDB.Model{provider: provider}), do: to_string(provider)

  defp model_provider(spec) do
    {provider, _id} = split_spec(spec)
    provider
  end

  defp split_spec(spec) do
    case String.split(spec, ":", parts: 2) do
      [provider, id] -> {provider, id}
      [id] -> {nil, id}
    end
  end

  defp error_type(:exception, metadata), do: describe_error(metadata.reason)

  defp error_type(:stop, %{outcome: outcome, reason: reason}) when outcome in [:error, :crash],
    do: describe_error(reason)

  defp error_type(:stop, %{outcome: :crash}), do: "crash"
  defp error_type(:stop, %{status: :error, reason: reason}), do: describe_error(reason)
  defp error_type(:stop, _metadata), do: nil

  defp describe_error(%{__exception__: true, __struct__: module}), do: inspect(module)
  defp describe_error(reason) when is_atom(reason), do: to_string(reason)
  defp describe_error({reason, _detail}) when is_atom(reason), do: to_string(reason)
  defp describe_error(_reason), do: "error"

  defp mark_status(_span, nil), do: :ok

  defp mark_status(span, type) do
    :otel_span.set_attribute(span, "error.type", type)
    :otel_span.set_status(span, :opentelemetry.status(:error, type))
  end
end
