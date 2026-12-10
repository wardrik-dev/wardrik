if Code.ensure_loaded?(Wardrik.Middleware) do
  defmodule Wardrik.Ceiling do
    @moduledoc """
    A limit on spending that your app defines: what it counts, where the limit sits, and what
    approving more means.

    Wardrik does the rest. Before each model call it asks your ceiling whether the call may run.
    After each model and tool call it tells your ceiling what the call spent. When your ceiling
    asks, the model call waits for a person, and their answer comes back to your ceiling.

        defmodule MyApp.TeamCeiling do
          @behaviour Wardrik.Ceiling

          @impl true
          def check(_context, team) do
            if MyApp.Spend.over?(team),
              do: {:ask, "The team has spent its $20 for today. Allow $20 more?"},
              else: :allow
          end

          @impl true
          def record(spent, team), do: MyApp.Spend.add(team, spent.amounts)

          @impl true
          def approve(_approval, team), do: MyApp.Spend.raise(team)
        end

    Give it to an agent as middleware, with the options your callbacks receive:

        middleware: [{Wardrik.Ceiling, {MyApp.TeamCeiling, "growth"}}]

    ## What Wardrik does

      * Calls `c:check/2` before each model call. `{:ask, message}` parks the call on a
        `Wardrik.Ceiling.Ask`, as the interrupt `"model"`. `{:deny, message}` ends the turn
        with the message.
      * Calls `c:record/2` after each model and tool call that spent something. A tool call's
        spending includes its subagents', so a subagent's own calls aren't recorded twice.
      * Calls `c:approve/2` when someone approves, then runs the model call. Your ceiling may
        refuse the approval with `{:error, message}`, for example when the person who approved
        may not.
      * A rejected call, or one nobody answered within the `approval_timeout`, ends the turn with
        its reason. Your ceiling isn't called.
      * Each answer is recorded as `[:wardrik, :interrupt, :resolved]`.

    Answer a waiting call as you answer a policy's ask:

        WardrikCore.resume(agent, %{"model" => :approve}, %{by: "user:maria"})
        WardrikCore.resume(agent, %{"model" => {:deny, "Not this month."}})
    """
    @behaviour Wardrik.Middleware

    alias Wardrik.Ceiling.Approval
    alias Wardrik.Ceiling.Ask
    alias Wardrik.Ceiling.Spent
    alias Wardrik.Context
    alias Wardrik.Policy.Answer
    alias Wardrik.Resume

    @doc "Decides whether the next model call may run."
    @callback check(Context.t(), opts :: term()) ::
                :allow | {:ask, String.t()} | {:deny, String.t()}

    @doc "Records what a model or tool call spent."
    @callback record(Spent.t(), opts :: term()) :: :ok

    @doc "Acts on a person's approval, such as granting more to spend."
    @callback approve(Approval.t(), opts :: term()) :: :ok | {:error, String.t()}

    @measured [:input_tokens, :output_tokens, :usd, :unpriced_calls]

    @impl Wardrik.Middleware
    def formats, do: [Ask]

    @impl Wardrik.Middleware
    def call(%Context{step: :generate} = context, next, ceiling) do
      case answer(context) do
        nil -> check(context, next, ceiling)
        answer -> handle_answer(answer, context, next, ceiling)
      end
    end

    def call(%Context{step: {:tool_call, _call}} = context, next, ceiling),
      do: count(context, next, ceiling)

    def call(context, next, _ceiling), do: next.(context)

    defp check(context, next, {module, opts} = ceiling) do
      case module.check(context, opts) do
        :allow ->
          count(context, next, ceiling)

        {:deny, message} ->
          {:error, message}

        {:ask, message} ->
          {:park, %Ask{message: message, labels: Context.labels(context)}, context}
      end
    end

    defp answer(%Context{resume: %Resume{reason: %Ask{}, input: input}}) when is_map(input),
      do: Map.get(input, "model")

    defp answer(_context), do: nil

    defp handle_answer({:deny, reason} = answer, context, _next, _ceiling) do
      Answer.resolve(context, "model", answer)
      {:error, reason}
    end

    defp handle_answer(answer, context, next, {module, opts} = ceiling) do
      approval = %Approval{context: context, note: note(answer), by: by(context.resume.metadata)}

      case module.approve(approval, opts) do
        :ok ->
          Answer.resolve(context, "model", answer)
          count(context, next, ceiling)

        {:error, reason} ->
          Answer.resolve(context, "model", {:deny, reason})
          {:error, reason}
      end
    end

    defp note({:approve, note}), do: note
    defp note(:approve), do: nil

    defp by(%{by: by}), do: by
    defp by(_metadata), do: nil

    defp count(%Context{subagent: name} = context, next, _ceiling) when is_binary(name),
      do: next.(context)

    defp count(context, next, {module, opts}) do
      case next.(context) do
        {:ok, after_step} = done ->
          spent = compute_spent(context.measurements, after_step.measurements)

          if map_size(spent) > 0,
            do: :ok = module.record(%Spent{context: after_step, amounts: spent}, opts)

          done

        other ->
          other
      end
    end

    defp compute_spent(before, measured) do
      @measured
      |> Map.new(&{&1, Map.get(measured, &1, 0) - Map.get(before, &1, 0)})
      |> Map.reject(fn {_key, amount} -> amount == 0 end)
    end
  end
end
