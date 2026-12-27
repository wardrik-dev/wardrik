if Code.ensure_loaded?(Wardrik.Middleware) do
  defmodule Wardrik.Policy.Middleware do
    @moduledoc """
    A `Wardrik.Middleware` that holds an agent to one or more policies.

        middleware: [{Wardrik.Policy.Middleware, Wardrik.Policy.new!(deny: ["shell/*"])}]
        middleware: [{Wardrik.Policy.Middleware, [app_policy, agent_policy]}]

      * Decides each tool call by the rules and judge before it runs. A refusal becomes the call's
        error. A call to a tool the agent doesn't have isn't decided. It fails, and asks no one.
      * A direct call, one that a message names for the agent to make itself, asks a person
        unless a rule or the judge allows it. A policy's `default` doesn't allow it, and neither
        does having no policy. See `Wardrik.Context.direct_call/1`.
      * Checks each model call against the budgets, and counts its cost. Spending survives restarts.
      * Each judge call is recorded as `wardrik.evaluation.completed`, with its answers and cost.
        Budgets count it; the tool call's own cost leaves it out.

    ## Answering an ask

    A call that asks parks on a `Wardrik.Policy.Ask`. Answer by tool call ID, or `"model"`:

        WardrikCore.resume(agent, %{"call_123" => :approve}, %{by: "user:maria"})
        WardrikCore.resume(agent, %{"call_123" => {:approve, "Checked with finance."}})
        WardrikCore.resume(agent, %{"model" => {:deny, "Over budget for today."}})

      * A note reaches the model beside the result. A reason reaches it as the call's error.
      * An answer to an `:in_doubt` call also answers its ask.

    ## A tool's own confirmation

    A tool can ask a person to confirm its call, as `Wardrik.Tool.Confirmation` describes. The
    policy decides first, so a tool asks only where the policy allows the call, or after a person
    approves the policy's ask. The call then waits on the tool's confirmation, and it's recorded
    as decided with the cause `:tool`. A person answers it by tool call ID, as they answer an ask.
    A denial refuses the call before the tool runs again. A tool that asks the person to type a
    phrase, with a `Wardrik.Tool.Challenge`, is answered the same way.

    ## Events

    Each decision is set on the step's span as `"wardrik.policy.decision"`. These go through
    `WardrikCore.Event`:

      * `[:wardrik_policy, :decision]` - every decision.
      * `[:wardrik_policy, :answer]` - every answer, with the `metadata` given to
        `WardrikCore.resume/3`.
      * `[:wardrik, :tool_call, :decided]` - a tool call the policy allowed, refused or held for a
        person. A held call that resumes with an answer isn't decided again. It carries what the
        policy decided on: the `call` with its arguments, the call's `resources`, the tool's
        `annotations` that are `true`, and the run's `labels`.
      * `[:wardrik, :tool_call, :denied]` - a tool call refused by a policy or a person.
      * `[:wardrik, :interrupt, :resolved]` - an ask answered.

    The first two carry `agent_id`, `span`, `call` (`nil` for a model call) and `labels`.
    """
    @behaviour Wardrik.Middleware

    alias Wardrik.Context
    alias Wardrik.Policy.Answer
    alias Wardrik.Policy.Ask
    alias Wardrik.Policy.Decision
    alias Wardrik.Policy.Spending
    alias Wardrik.Resume
    alias Wardrik.Tool
    alias Wardrik.Tool.Challenge
    alias Wardrik.Tool.Confirmation

    @impl Wardrik.Middleware
    def formats, do: [Ask, Spending.Spent, Spending.Counted]

    @impl Wardrik.Middleware
    def call(%Context{step: {:tool_call, call}} = context, next, policies) do
      resumed? = context.resume != nil

      if resumed? or Context.tool(context, call) != nil,
        do: check_call(context, call, next, policies),
        else: refuse(context, call, "Unknown tool: #{call.name}")
    end

    def call(%Context{step: :generate} = context, next, policies) do
      policies = List.wrap(policies)

      context =
        context
        |> Spending.start(policies)
        |> Spending.catch_up(policies)

      metered = &record_spending(&1, next, policies)

      case Spending.explain(context, policies) do
        %Decision{effect: :allow} ->
          metered.(context)

        decision ->
          emit(:decision, context, nil, %{decision: decision})

          approved = fn resumed ->
            resumed
            |> Spending.grant(policies)
            |> metered.()
          end

          follow(decision, decide(context, decision), nil, metered, approved)
      end
    end

    def call(context, next, _policies), do: next.(context)

    defp check_call(context, call, next, policies) do
      decision =
        policies
        |> Wardrik.Policy.explain(call.name, decide_opts(context, call))
        |> hold_direct(Context.direct_call(context), call)
        |> hold_confirmation(context.resume, call)

      emit(:decision, context, call, %{decision: decision})

      context =
        context
        |> decide(decision)
        |> Context.add_reported(decision.measurements)

      run = fn context ->
        context
        |> next.()
        |> record_confirmation(call)
      end

      follow(decision, context, call, run, run)
    end

    defp hold_direct(
           %Decision{effect: :allow, cause: :no_rule} = decision,
           %{id: id},
           %{id: id} = call
         ) do
      message = "Run #{call.name}? It was asked for directly, and no rule allows it."
      %{decision | effect: :ask, message: message}
    end

    defp hold_direct(decision, _direct, _call), do: decision

    defp hold_confirmation(%Decision{effect: :deny} = decision, _resume, _call), do: decision

    defp hold_confirmation(
           decision,
           %Resume{reason: %Confirmation{message: message}, input: %{} = input},
           %{id: id}
         )
         when is_map_key(input, id),
         do: %{decision | effect: :ask, cause: :tool, message: message}

    defp hold_confirmation(
           decision,
           %Resume{reason: %Challenge{message: message}, input: %{} = input},
           %{id: id}
         )
         when is_map_key(input, id),
         do: %{decision | effect: :ask, cause: :tool, message: message}

    defp hold_confirmation(decision, _resume, _call), do: decision

    defp record_confirmation(
           {:ok, %Context{response: {:park, %Confirmation{message: message}}} = context} = result,
           call
         ) do
      record_decision(context, call, %Decision{effect: :ask, cause: :tool, message: message})
      result
    end

    defp record_confirmation(
           {:ok, %Context{response: {:park, %Challenge{message: message}}} = context} = result,
           call
         ) do
      record_decision(context, call, %Decision{effect: :ask, cause: :tool, message: message})
      result
    end

    defp record_confirmation(result, _call), do: result

    defp record_spending(context, next, policies) do
      with {:ok, context} <- next.(context), do: {:ok, Spending.record(context, policies)}
    end

    defp follow(%Decision{effect: :allow} = decision, context, call, run, _approved) do
      record_decision(context, call, decision)
      run.(context)
    end

    defp follow(
           %Decision{effect: :deny, message: message} = decision,
           context,
           call,
           _run,
           _approved
         ) do
      record_decision(context, call, decision)
      deny(context, call, message, "hook")
      refuse(context, call, message)
    end

    defp follow(
           %Decision{effect: :ask, message: message} = decision,
           context,
           call,
           _run,
           approved
         ) do
      case answer(context, call) do
        nil ->
          record_decision(context, call, decision)

          ask = %Ask{
            interrupt: interrupt(call),
            message: message,
            call: call,
            labels: Context.labels(context)
          }

          {:park, ask, context}

        answer ->
          emit(:answer, context, call, %{answer: answer, metadata: context.resume.metadata})
          resolve_answer(context, call, answer)
          handle_answer(answer, context, call, approved)
      end
    end

    defp interrupt(nil), do: "model_approval"
    defp interrupt(_call), do: "tool_approval"

    defp decide_opts(context, call) do
      context
      |> read_inputs(call)
      |> Map.put(:evaluate, &evaluate(context, &1, &2, &3))
      |> Map.to_list()
    end

    defp read_inputs(context, call) do
      annotations = annotations(Context.tool(context, call))

      %{
        arguments: call.arguments,
        resources: resources(annotations[:resources], call.arguments),
        annotations: annotations,
        labels: Context.labels(context)
      }
    end

    defp annotations(nil), do: %{}
    defp annotations(%Tool{annotations: annotations}), do: annotations

    defp resources(nil, _arguments), do: []
    defp resources(resources, arguments), do: resources.(arguments)

    defp evaluate(context, model, state, questions) do
      named =
        questions
        |> Enum.with_index()
        |> Map.new(fn {question, n} -> {"q#{n}", %{type: :boolean, instructions: question}} end)

      with {:ok, answers, measurements} <-
             WardrikCore.evaluate(context, model: model, state: state, questions: named),
           {:ok, probabilities} <- probabilities(answers, length(questions)) do
        {:ok, probabilities, measurements}
      end
    end

    defp probabilities(answers, count) do
      probabilities = for n <- 0..(count - 1), do: get_in(answers, ["q#{n}", "probability"])

      if Enum.all?(probabilities, &is_number/1),
        do: {:ok, probabilities},
        else: {:error, :no_answer}
    end

    defp answer(%Context{resume: %Resume{reason: %Ask{}, input: input}}, call) when is_map(input),
      do: Map.get(input, answer_id(call))

    defp answer(%Context{resume: %Resume{reason: %Confirmation{}, input: input}}, %{id: id})
         when is_map(input),
         do: Map.get(input, id)

    defp answer(%Context{resume: %Resume{reason: %Challenge{}, input: input}}, %{id: id})
         when is_map(input),
         do: Map.get(input, id)

    defp answer(%Context{resume: %Resume{reason: :in_doubt, input: input}}, %{id: id})
         when is_map(input),
         do: Map.get(input, id)

    defp answer(_context, _call), do: nil

    defp answer_id(nil), do: "model"
    defp answer_id(call), do: call.id

    defp resolve_answer(context, nil, answer), do: Answer.resolve(context, "model", answer)

    defp resolve_answer(context, call, answer),
      do: Answer.resolve(context, call.id, answer, tool_call: call.id)

    defp handle_answer(:approve, context, _call, next), do: next.(context)

    defp handle_answer({:approve, note}, context, _call, next),
      do: with({:ok, context} <- next.(context), do: {:ok, note(context, note)})

    defp handle_answer({:deny, reason}, context, call, _next) do
      deny(context, call, reason, decider(context.resume.metadata))
      refuse(context, call, reason)
    end

    defp decider(%{expired: true}), do: "timeout"
    defp decider(_metadata), do: "person"

    defp refuse(_context, nil, message), do: {:error, message}
    defp refuse(context, _call, message), do: {:ok, %{context | response: {:error, message}}}

    defp decide(context, decision),
      do: Context.attribute(context, "wardrik.policy.decision", decision)

    defp emit(event, context, call, metadata) do
      WardrikCore.Event.emit(
        context,
        [:wardrik_policy, event],
        %{},
        Map.merge(
          %{
            agent_id: context.agent_id,
            span: context.span,
            call: call,
            labels: Context.labels(context)
          },
          metadata
        )
      )
    end

    @doc false
    @spec record_decision(Context.t(), Wardrik.ToolCall.t() | nil, Decision.t()) :: :ok
    def record_decision(_context, nil, _decision), do: :ok

    def record_decision(context, call, decision) do
      inputs = read_inputs(context, call)
      flags = take_flags(inputs.annotations)

      WardrikCore.Event.emit(context, [:wardrik, :tool_call, :decided], %{}, %{
        agent_id: context.agent_id,
        span: context.span,
        call: call,
        resources: inputs.resources,
        annotations: flags,
        labels: inputs.labels,
        decision: describe_decision(decision)
      })
    end

    defp take_flags(annotations),
      do: for({name, true} <- annotations, into: %{}, do: {name, true})

    defp describe_decision(decision) do
      decision
      |> Map.take([:effect, :cause, :message, :rule, :policy])
      |> Map.reject(fn {_field, value} -> is_nil(value) end)
    end

    @doc false
    @spec record_denial(Context.t(), Wardrik.ToolCall.t(), String.t()) :: :ok
    def record_denial(context, call, reason), do: deny(context, call, reason, "hook")

    defp deny(_context, nil, _reason, _by), do: :ok

    defp deny(context, call, reason, by) do
      WardrikCore.Event.emit(context, [:wardrik, :tool_call, :denied], %{}, %{
        agent_id: context.agent_id,
        span: context.span,
        tool: %{name: call.name, call: %{id: call.id}},
        reason: reason,
        decided: %{by: by}
      })
    end

    defp note(%Context{response: {:ok, result}} = context, note),
      do: %{context | response: {:ok, %{"result" => result, "note" => note}}}

    defp note(context, _note), do: context
  end
end
