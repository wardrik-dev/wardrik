defmodule WardrikCore.Telemetry do
  @moduledoc """
  The events an agent emits, to `:telemetry` and to its `WardrikCore.Events` module.

  [Events](events.md) introduces the events, and [Tracing](tracing.md) sends them to a tracing
  service.

  Every event's metadata has `agent_id` and `conversation`. Each line lists the other metadata,
  then the measurements.

  ## Events

    * `[:wardrik_core, :agent, :start]` - `state`
    * `[:wardrik_core, :agent, :stop]` - `reason`
    * `[:wardrik_core, :message, :queued]` - `message`. Measures `queued`.
    * `[:wardrik_core, :message, :delta]` - `span`, `kind` (`:content` or `:thinking`), `text`.
    * `[:wardrik_core, :turn, :start]` - `kind`, `span`, `message_ids`, the `triggers` that sent those
      messages, and the `metadata` given to `WardrikCore.resume/3`.
    * `[:wardrik_core, :turn, :stop]` - `kind`, `span`, `outcome`, and `messages` added, `reason`
      it parked or failed, or `kept` and `dropped` when interrupted. Measures `duration`. An agent
      that stops while a resumed turn runs, before the turn's first checkpoint, emits this event
      with the outcome `:park` and the calls the turn parked on, just before `[:wardrik_core,
      :agent, :stop]`. The agent waits on those calls again when it starts, because one of them may
      have run.
    * `[:wardrik_core, :turn, :checkpoint]` - measures `calls`.
    * `[:wardrik_core, :tool_call, :exit]` - `call`, `reason`.
    * `[:wardrik_core, :tool_call, :replayed]` - `span`, `call`, `response`. A turn that carries on after
      a crash used the call's saved result, and didn't run the call again.
    * `[:wardrik_core, :step, :start]` - `step`, `span`, and `model` for `:generate`.
    * `[:wardrik_core, :step, :stop]` - `step`, `span`, `status`, `attributes`, and `response` or
      `reason`. Measures `duration` and what the step measured, less what its own steps' events
      report (`Wardrik.Context.add_reported/2`). A `WardrikCore.evaluate/2` call is the step
      `{:evaluate, model}`, with its answers as `response`. A `:generate` step that finished has
      `called_model`, the model that answered, which differs from `model` if `model` names an
      endpoint or middleware moved the call to another model.
    * `[:wardrik_core, :step, :exception]` - `step`, `span`, `kind`, `reason`, `stacktrace`.
    * `[:wardrik_core, :subagent, :started]` - `span`, `agent`, `prompt`.
    * `[:wardrik_core, :subagent, :progress]` - `span`, `agent`, `call`, `tool_calls`.
    * `[:wardrik_core, :subagent, :completed]` - `span`, `agent`, `message`, `duration_ms`,
      `tool_calls`, `measurements`.
    * `[:wardrik_core, :subagent, :failed]` - `span`, `agent`, `error`, `duration_ms`,
      `tool_calls`, `measurements`.
  """

  alias Wardrik.Context
  alias WardrikCore.Event
  alias WardrikCore.Span

  @doc false
  @spec span(Context.t(), Context.step(), Wardrik.Middleware.next()) ::
          Wardrik.Middleware.result()
  def span(%Context{} = context, step, fun) do
    inner = %{context | step: step, span: child(context, step), attributes: principals(context)}
    start = start(inner, step)

    began = System.monotonic_time()

    Event.emit(
      context,
      [:wardrik_core, :step, :start],
      %{system_time: System.system_time()},
      start
    )

    try do
      result = fun.(inner)

      measured =
        result
        |> measure(context)
        |> Map.put(:duration, System.monotonic_time() - began)

      Event.emit(
        context,
        [:wardrik_core, :step, :stop],
        measured,
        start
        |> Map.merge(finish(result))
        |> Map.merge(describe_call(step, result))
      )

      result
    catch
      kind, reason ->
        failed = Map.merge(start, %{kind: kind, reason: reason, stacktrace: __STACKTRACE__})
        duration = %{duration: System.monotonic_time() - began}
        Event.emit(context, [:wardrik_core, :step, :exception], duration, failed)
        :erlang.raise(kind, reason, __STACKTRACE__)
    end
  end

  defp start(context, :generate),
    do: %{agent_id: context.agent_id, span: context.span, step: :generate, model: context.model}

  defp start(context, step), do: %{agent_id: context.agent_id, span: context.span, step: step}

  defp principals(context) do
    %{}
    |> put_id("enduser.id", Context.acting_for(context))
    |> put_id("wardrik.agent.principal.id", context.principal)
  end

  defp put_id(attributes, _key, nil), do: attributes
  defp put_id(attributes, key, principal), do: Map.put(attributes, key, principal.id)

  defp child(%Context{span: nil}, _step), do: Span.root()

  defp child(context, {:tool_call, call}) do
    replies = Enum.count(context.messages, &(&1.role == :assistant))
    Span.child(context.span, key: "#{replies}/#{call.id}")
  end

  defp child(context, _step), do: Span.child(context.span)

  defp finish({:ok, context}),
    do: %{status: :ok, response: context.response, attributes: context.attributes}

  defp finish({:park, reason, context}),
    do: %{
      status: :park,
      reason: reason,
      response: context.response,
      attributes: context.attributes
    }

  defp finish({:error, reason}), do: %{status: :error, reason: reason, attributes: %{}}

  defp describe_call(:generate, {:ok, context}),
    do: %{called_model: Context.spec(context, context.model)}

  defp describe_call(_step, _result), do: %{}

  defp measure({:ok, after_step}, before), do: compute_gain(after_step, before)
  defp measure({:park, _reason, after_step}, before), do: compute_gain(after_step, before)
  defp measure({:error, _reason}, _before), do: %{}

  defp compute_gain(%Context{measurements: now}, %Context{measurements: before}) do
    now
    |> Map.new(fn {key, amount} -> {key, amount - Map.get(before, key, 0)} end)
    |> Context.drop_reported()
    |> Map.reject(fn {_key, amount} -> amount == 0 end)
  end
end
