defmodule Wardrik.Workflow.Ask do
  @moduledoc """
  A step that asks an agent, written as `agent:` with a `prompt:`.

  It's one kind of step in a `Wardrik.Workflow`. [Run workflows](workflows.md) shows one in a
  whole workflow.

      - id: review
        agent: reviewer
        prompt: |
          Review the change in ${{ needs.code.outputs.branch }}.
        outputs:
          verdict:
            type: string
            enum: [approve, changes]
          notes:
            type: string

    * `agent` is the name that the run's owner gave the agent. `Wardrik.AgentDirectory` finds the
      agent by that name. Without a directory, it is the agent's ID.
    * Each step of each run asks in a conversation of its own.
    * `outputs` names what the agent must give back, each with a JSON Schema. The agent gives every
      one of them with the tool `workflow_result`, and the step's outputs hold them, so `if` and
      later steps read `steps.review.outputs.verdict`. The tool refuses outputs that don't match
      the schemas, so the agent can fix them. An agent that answers without them fails the step.
      See `Wardrik.Workflows.Outputs`.
    * A step without `outputs` has one output, `text`, the agent's reply.
  """

  @behaviour Wardrik.Workflow.Action

  alias Wardrik.Expression.Template
  alias Wardrik.Workflow.Attempt
  alias Wardrik.Workflow.Fields
  alias Wardrik.Workflow.Result
  alias Wardrik.Workflows.Asks

  @give_outputs "When you're done, call the tool workflow_result with the step's outputs."

  @enforce_keys [:agent, :prompt, :outputs]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{
          agent: String.t(),
          prompt: Template.t(),
          outputs: %{String.t() => map()}
        }

  @impl Wardrik.Workflow.Action
  def keys, do: ["agent", "prompt", "outputs"]

  @impl Wardrik.Workflow.Action
  def decode(fields, opts) do
    where = Keyword.fetch!(opts, :at)
    contexts = Keyword.fetch!(opts, :contexts)

    with {:ok, agent} <- fetch_agent(fields, where),
         {:ok, prompt} <- fetch_prompt(fields, contexts, where),
         {:ok, outputs} <- fetch_outputs(fields, where),
         do: {:ok, %__MODULE__{agent: agent, prompt: prompt, outputs: outputs}}
  end

  @impl Wardrik.Workflow.Action
  def run(%__MODULE__{} = ask, %Attempt{} = attempt) do
    case Template.render(ask.prompt, attempt.contexts) do
      {:ok, prompt} -> answer(ask, attempt, prompt)
      {:error, why} -> Result.failure("The prompt couldn't be written: #{why}")
    end
  end

  defp answer(%__MODULE__{outputs: outputs} = ask, attempt, prompt) when map_size(outputs) == 0 do
    case Asks.ask(attempt, ask.agent, prompt) do
      {:ok, text, usage} ->
        %Result{status: :success, outputs: %{"text" => text}, log: text, usage: usage}

      {:error, why, usage} ->
        %{Result.failure(why) | usage: usage}
    end
  end

  defp answer(ask, attempt, prompt) do
    asked = prompt <> "\n\n" <> @give_outputs

    case Asks.ask(attempt, ask.agent, asked) do
      {:ok, text, usage} ->
        result =
          attempt
          |> Asks.fetch_result()
          |> conclude(text)

        %{result | usage: usage}

      {:error, why, usage} ->
        %{Result.failure(why) | usage: usage}
    end
  end

  defp conclude({:ok, outputs}, text), do: %Result{status: :success, outputs: outputs, log: text}
  defp conclude({:error, why}, _text), do: Result.failure(why)

  @doc "Returns the JSON Schema of the object that holds every output of `ask`."
  @spec schema(t()) :: map()
  def schema(%__MODULE__{outputs: outputs}) do
    %{
      "type" => "object",
      "properties" => outputs,
      "required" => Map.keys(outputs),
      "additionalProperties" => false
    }
  end

  defp fetch_agent(%{"agent" => agent}, _where) when is_binary(agent) and agent != "",
    do: {:ok, agent}

  defp fetch_agent(_fields, where),
    do: {:error, "#{where}: agent is an agent's name given as text"}

  defp fetch_prompt(fields, contexts, where) do
    case Fields.fetch_template(fields, "prompt", contexts, where) do
      {:ok, nil} -> {:error, "#{where}: an agent step needs a prompt"}
      result -> result
    end
  end

  defp fetch_outputs(fields, where) do
    case Map.get(fields, "outputs", %{}) do
      outputs when is_map(outputs) -> check_outputs(outputs, "#{where}.outputs")
      _other -> {:error, "#{where}: outputs is a map of names to JSON Schemas"}
    end
  end

  defp check_outputs(outputs, where) do
    schema = %{"type" => "object", "properties" => outputs}

    with :ok <- check_output_names(outputs, where),
         {:ok, _root} <- build_schema(schema, where),
         do: {:ok, outputs}
  end

  defp check_output_names(outputs, where) do
    outputs
    |> Map.keys()
    |> Enum.find_value(:ok, &refuse_output_name(&1, where))
  end

  defp refuse_output_name(name, where) do
    case Fields.check_name(name, where) do
      {:ok, _name} -> nil
      {:error, why} -> {:error, why}
    end
  end

  defp build_schema(schema, where) do
    case JSV.build(schema) do
      {:ok, root} -> {:ok, root}
      {:error, _error} -> {:error, "#{where} isn't a map of names to JSON Schemas"}
    end
  end
end
