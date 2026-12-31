defmodule Wardrik.EventLog.Encoder do
  @moduledoc false

  alias Wardrik.EventLog.CloudEvent
  alias Wardrik.EventLog.Encoder.Value
  alias WardrikCore.Event
  alias WardrikCore.Span

  @envelope [:agent_id, :conversation, :span]

  # A host's own event, from `Wardrik.record_event/3`.
  @recorded [:wardrik, :event, :recorded]

  @doc "Encodes `event` as CloudEvents for `deployment`. Returns `[]` for an event with no agent."
  @spec encode(Event.t(), String.t()) :: [CloudEvent.t()]
  def encode(
        %Event{name: @recorded, metadata: %{agent_id: agent_id} = metadata} = event,
        deployment
      ) do
    subject = CloudEvent.subject(agent_id)
    opts = [subject: subject, data: metadata.data] ++ cloud_event_options(event, deployment)

    [CloudEvent.new_host_event(metadata.type, opts)]
  end

  def encode(%Event{metadata: %{agent_id: _agent_id}} = event, deployment) do
    opts = cloud_event_options(event, deployment)

    event
    |> describe()
    |> Enum.map(fn {type, subject, data} ->
      CloudEvent.new(type, [subject: subject, data: data] ++ opts)
    end)
  end

  def encode(%Event{}, _deployment), do: []

  defp cloud_event_options(%Event{metadata: metadata} = event, deployment),
    do: [
      deployment: deployment,
      log: {metadata.agent_id, metadata[:conversation]},
      time: event.time,
      span: metadata[:span]
    ]

  defp describe(%Event{name: [:wardrik, :tool_call, :decided], metadata: metadata}) do
    data =
      metadata
      |> Map.take([:resources, :annotations, :labels, :decision])
      |> Value.json()
      |> Map.put("tool", tool(metadata.call))

    [{"tool_call.decided", "tool_calls/" <> metadata.call.id, data}]
  end

  defp describe(%Event{name: [:wardrik, noun, verb], metadata: metadata}) do
    data =
      metadata
      |> Map.drop(@envelope)
      |> Value.json()

    [{"#{noun}.#{verb}", subject(noun, metadata), data}]
  end

  defp describe(%Event{name: [:wardrik_core | name]} = event), do: core(name, event)
  defp describe(_event), do: []

  defp core([:agent, :start], %{metadata: metadata}) do
    [
      {"agent.started", CloudEvent.subject(metadata.agent_id),
       Value.put(
         %{
           "agent" => %{"id" => metadata.agent_id},
           "node" => Atom.to_string(node()),
           "status" => agent_status(metadata.state)
         },
         "conversation",
         metadata[:conversation] && %{"id" => metadata.conversation}
       )}
    ]
  end

  defp core([:agent, :stop], %{metadata: metadata}),
    do: [
      {"agent.stopped", CloudEvent.subject(metadata.agent_id),
       %{"agent" => %{"id" => metadata.agent_id}}}
    ]

  defp core([:message, :queued], %{metadata: %{message: message}}) do
    encoded = Value.message(message)
    sender = Value.principal(message.metadata[:principal])
    via = Value.encode_actor(message.metadata[:actor])
    trigger = message.metadata[:trigger]
    action = message.metadata[:action]
    private = message.metadata[:private]
    context = message.metadata[:context]

    data =
      %{"message" => encoded}
      |> Value.put("sender", sender)
      |> Value.put("via", via)
      |> Value.put("trigger", trigger)
      |> Value.put("action", action)
      |> Value.put("private", private)
      |> Value.put("context", context)

    [{"message.created", "messages/" <> message.metadata[:id], data}]
  end

  defp core([:turn, :start], %{metadata: %{kind: :run} = metadata}) do
    run =
      %{}
      |> Value.put("message_ids", metadata[:message_ids])
      |> Value.put("triggers", metadata[:triggers])

    [run("run.started", metadata, %{}, run)]
  end

  defp core([:turn, :start], %{metadata: %{kind: :resume} = metadata}),
    do: [run("run.resumed", metadata, %{})]

  defp core([:turn, :stop], event), do: [stop(event.metadata.outcome, event)]
  defp core([:message, :delta], %{metadata: metadata}), do: [delta(metadata)]

  defp core([:message, :retrying], %{metadata: metadata}),
    do: [about_message("message.retrying", metadata.span, retry(metadata))]

  defp core([:tool_call, :retrying], %{metadata: %{call: call} = metadata}) do
    retried = retry(metadata)
    [{"tool_call.retrying", "tool_calls/" <> call.id, Map.put(retried, "tool", tool(call))}]
  end

  defp core([:step, :start], %{metadata: metadata}), do: step_started(metadata.step, metadata)
  defp core([:step, :stop], event), do: step_stopped(event.metadata.step, event)
  defp core([:step, :exception], event), do: step_failed(event.metadata.step, event)

  defp core([:tool_call, :exit], %{metadata: %{call: call, reason: reason}}),
    do: [
      {"tool_call.completed", "tool_calls/" <> call.id,
       error_status(%{"tool" => tool(call), "replayed" => false}, describe_exit(reason))}
    ]

  defp core([:tool_call, :replayed], %{metadata: %{call: call, response: response} = metadata}) do
    replayed = %{"tool" => tool(call, response), "replayed" => true}
    data = tool_status(replayed, response, metadata)
    [{"tool_call.completed", "tool_calls/" <> call.id, data}]
  end

  defp core([:subagent, :started], %{metadata: metadata}),
    do: [subagent("subagent.started", metadata, %{"prompt" => metadata.prompt})]

  defp core([:subagent, :progress], %{metadata: metadata}),
    do: [
      subagent("subagent.progress", metadata, %{
        "tool" => tool(metadata.call),
        "tool_calls" => metadata.tool_calls
      })
    ]

  defp core([:subagent, :completed], %{metadata: metadata}),
    do: [
      subagent(
        "subagent.completed",
        metadata,
        summary(metadata, %{"message" => Value.message(metadata.message)})
      )
    ]

  defp core([:subagent, :failed], %{metadata: metadata}),
    do: [
      subagent(
        "subagent.failed",
        metadata,
        summary(metadata, %{"error" => Value.error(metadata.error)})
      )
    ]

  defp core(_internal, _event), do: []

  defp summary(%{measurements: measurements} = metadata, data) do
    data
    |> Map.merge(%{
      "duration_ms" => metadata.duration_ms,
      "tool_calls" => metadata.tool_calls,
      "cost" => Value.cost(measurements, "catalog")
    })
    |> Value.put("usage", Value.usage(measurements))
  end

  defp subagent(type, metadata, data),
    do:
      {type, CloudEvent.subject(metadata.agent_id),
       Map.put(data, "agent", %{"name" => metadata.agent.name})}

  defp stop(:ok, %{metadata: metadata}),
    do:
      run("run.completed", metadata, %{
        "messages" => Enum.map(metadata.messages, &Value.message/1)
      })

  defp stop(:park, %{metadata: metadata}),
    do: run("run.interrupted", metadata, %{"interrupts" => interrupts(metadata.reason)})

  defp stop(:interrupted, event) do
    run("run.cancelled", event.metadata, %{
      "dropped" => event.metadata.dropped,
      "kept" => event.metadata.kept,
      "resolution" => "stopped",
      "duration_ms" => milliseconds(event.measurements)
    })
  end

  defp stop(:timeout, %{metadata: metadata}),
    do: run("run.deadline_exceeded", metadata, %{"message_count" => metadata.kept})

  defp stop(:crash, %{metadata: metadata}),
    do: run("run.failed", metadata, %{"error" => Value.error(:crash)})

  defp stop(:error, %{metadata: metadata}),
    do: run("run.failed", metadata, %{"error" => Value.error(metadata.reason)})

  defp run(type, %{span: %Span{trace: trace}}, data, run \\ %{}),
    do: {type, "runs/" <> trace, Map.put(data, "run", Map.put(run, "id", trace))}

  defp retry(metadata) do
    %{
      "attempt" => metadata.attempt,
      "attempts" => metadata.attempts,
      "wait_ms" => metadata.wait_ms,
      "error" => Value.error(metadata.reason)
    }
  end

  defp delta(%{kind: kind, span: span, text: text}),
    do: about_message(delta_type(kind), span, %{"delta" => text})

  defp delta_type(:content), do: "message.delta"
  defp delta_type(:thinking), do: "reasoning.delta"

  defp step_started(:generate, %{span: span, model: model}) do
    {_provider, name} = model_parts(model)

    started = %{"request" => %{"model" => name}, "decided" => default()}
    data = Value.put(started, "provider", provider(model))

    [about_message("message.started", span, data)]
  end

  defp step_started({:tool_call, call}, _metadata),
    do: [
      {"tool_call.started", "tool_calls/" <> call.id,
       %{"tool" => tool(call), "decided" => default()}}
    ]

  defp step_started({:step, name}, %{span: span}),
    do: [{"step.started", "steps/" <> span.id, %{"step" => %{"name" => name}}}]

  defp step_started({:evaluate, _model}, _metadata), do: []

  defp step_started(:turn, _metadata), do: []

  defp step_stopped(:generate, %{metadata: %{status: :park}}), do: []

  defp step_stopped(:generate, %{metadata: metadata, measurements: measurements}) do
    id = message_id(metadata.span)

    data =
      %{"message" => answer(metadata, id), "duration_ms" => milliseconds(measurements)}
      |> status(metadata)
      |> Value.put("response", response(metadata[:response]))
      |> Value.put("provider", provider(metadata[:called_model]))
      |> Value.put("usage", Value.usage(measurements))
      |> add_cost(metadata, measurements)

    [{"message.completed", "messages/" <> id, data}]
  end

  defp step_stopped({:tool_call, _call}, %{metadata: %{status: :park}}), do: []
  defp step_stopped({:tool_call, _call}, %{metadata: %{response: {:park, _reason}}}), do: []

  defp step_stopped({:tool_call, call}, %{metadata: metadata, measurements: measurements}) do
    data =
      %{"tool" => tool(call, metadata[:response]), "replayed" => false}
      |> tool_status(metadata[:response], metadata)
      |> Value.put("cost", Value.cost(measurements, "tool"))

    [{"tool_call.completed", "tool_calls/" <> call.id, data}]
  end

  defp step_stopped({:step, _name}, %{metadata: %{status: :park}}), do: []

  defp step_stopped({:step, _name}, %{metadata: metadata, measurements: measurements}),
    do: [
      {"step.completed", "steps/" <> metadata.span.id,
       status(%{"duration_ms" => milliseconds(measurements)}, metadata)}
    ]

  defp step_stopped({:evaluate, model}, %{metadata: metadata, measurements: measurements}) do
    data =
      %{"model" => model, "duration_ms" => milliseconds(measurements)}
      |> status(metadata)
      |> Value.put("answers", answers(metadata[:response]))
      |> Value.put("questions", get_in(metadata, [:attributes, "wardrik.evaluation.questions"]))
      |> Value.put("usage", Value.usage(measurements))
      |> judge_cost(metadata, measurements)

    [{"evaluation.completed", "evaluations/" <> metadata.span.id, data}]
  end

  defp step_stopped(:turn, _event), do: []

  defp step_failed(:turn, _event), do: []

  defp step_failed(step, %{metadata: metadata} = event),
    do:
      step_stopped(step, %{
        event
        | metadata: Map.merge(metadata, %{status: :error, reason: metadata.reason})
      })

  defp interrupts({:tool_calls, results}),
    do: for({call, {:park, reason}} <- results, do: interrupt(reason, call))

  defp interrupts(reason), do: [interrupt(reason, nil)]

  defp interrupt(reason, call) do
    {kind, message} = interruption(reason)
    decided = decide(reason, call)

    %{"id" => (call && call.id) || "model", "reason" => kind, "message" => message}
    |> Value.put("tool_call_id", call && call.id)
    |> Value.put("name", decided && decided.name)
    |> Value.put("arguments", decided && decided.arguments)
    |> Value.put("labels", labels(reason))
    |> Value.put("phrase", phrase(reason))
  end

  # The call a person decides on: the one a policy asked about, which may be made inside the call
  # that parked, such as a coding agent's request.
  defp decide(%{call: %{name: _name} = decided}, _call), do: decided
  defp decide(_reason, call), do: call

  defp labels(%{labels: [_ | _] = labels}), do: labels
  defp labels(_reason), do: nil

  defp phrase(%Wardrik.Tool.Challenge{phrase: phrase}), do: phrase
  defp phrase(_reason), do: nil

  defp interruption(%{interrupt: kind, message: message}), do: {kind, message}

  defp interruption(:in_doubt),
    do:
      {"in_doubt",
       "This call may have run, but its answer was lost. Approve it to run it again, or deny it."}

  defp interruption(_reason), do: {"tool_approval", "This call waits for a person to approve it."}

  defp answer(%{response: %ReqLLM.Response{message: %ReqLLM.Message{} = message}}, id),
    do: Value.message(message, id)

  defp answer(_unanswered, id), do: %{"id" => id, "parts" => []}

  defp response(%ReqLLM.Response{} = response) do
    %{"model" => response.model}
    |> Value.put("id", response.id)
    |> Value.put(
      "finish_reasons",
      response.finish_reason && [Atom.to_string(response.finish_reason)]
    )
  end

  defp response(_none), do: nil

  defp tool(call, response \\ nil),
    do: %{"name" => call.name, "call" => tool_call(call, response)}

  defp tool_call(call, response) do
    %{"id" => call.id}
    |> Value.put_capped("arguments", call.arguments)
    |> result(response)
  end

  defp add_cost(data, %{response: %ReqLLM.Response{}}, measurements),
    do: Map.put(data, "cost", Value.cost(measurements, "catalog"))

  defp add_cost(data, _unanswered, _measurements), do: data

  # Like a model call's: null on an answered call nobody prices, which isn't the same as free.
  defp judge_cost(data, %{status: :ok}, measurements),
    do: Map.put(data, "cost", Value.cost(measurements, "catalog"))

  defp judge_cost(data, _failed, _measurements), do: data

  defp answers({:ok, answers}) when is_map(answers), do: Value.json(answers)
  defp answers(_none), do: nil

  defp result(tool_call, {:ok, %ReqLLM.ToolResult{output: output}}),
    do: Value.put_capped(tool_call, "result", output)

  defp result(tool_call, {:ok, answer}), do: Value.put_capped(tool_call, "result", answer)
  defp result(tool_call, _no_answer), do: tool_call

  defp tool_status(data, {:ok, _answer}, _metadata), do: Map.put(data, "status", "ok")
  defp tool_status(data, {:error, reason}, _metadata), do: error_status(data, reason)
  defp tool_status(data, _response, metadata), do: error_status(data, metadata[:reason])

  defp status(data, %{status: :ok}), do: Map.put(data, "status", "ok")
  defp status(data, metadata), do: error_status(data, metadata[:reason])

  defp error_status(data, reason) do
    data
    |> Map.put("status", "error")
    |> Map.put("error", Value.error(reason))
  end

  defp describe_exit(:killed), do: "The call was stopped before it finished."
  defp describe_exit(reason), do: {:exit, reason}

  defp agent_status(:waiting), do: "parked"
  defp agent_status(:idle), do: "idle"
  defp agent_status(_running_or_due), do: "running"

  defp subject(:tool_call, %{tool: %{call: %{id: id}}}), do: "tool_calls/" <> id
  defp subject(:interrupt, %{interrupt: %{id: id}}), do: "interrupts/" <> id
  defp subject(_noun, %{agent_id: agent_id}), do: CloudEvent.subject(agent_id)

  defp about_message(type, span, data) do
    id = message_id(span)
    {type, "messages/" <> id, Map.put(data, "message", %{"id" => id})}
  end

  defp message_id(%Span{id: id}), do: "msg_" <> id

  defp provider(nil), do: nil

  defp provider(model) do
    {provider, _name} = model_parts(model)
    provider && %{"name" => provider}
  end

  defp model_parts(model) do
    case String.split(model, ":", parts: 2) do
      [provider, name] -> {provider, name}
      [name] -> {nil, name}
    end
  end

  defp default, do: %{"by" => "default"}

  defp milliseconds(%{duration: duration}),
    do: System.convert_time_unit(duration, :native, :millisecond)
end
