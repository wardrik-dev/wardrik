defmodule Wardrik.Workflow.Call do
  @moduledoc """
  A step that calls one of an agent's tools, written as `uses: tool/NAME` with the `agent:` whose
  tool it is, and the tool's arguments under `with:`.

  It's one kind of step in a `Wardrik.Workflow`. `Wardrik.Workflow.Ask` is the step that asks the
  agent's model instead. The agent's policy decides the call: see [Policies](policies.md). [Run
  workflows](workflows.md) introduces steps.

      - id: issue
        uses: tool/github/create_issue
        agent: triage
        with:
          title: Fix ${{ needs.find.outputs.error }}
          labels: [bug]
          assignees: ${{ fromJSON(needs.find.outputs.owners) }}

    * `NAME` is the tool's name in the agent's policy, such as `github/create_issue`
      or `read_file`.
    * `agent` is the name that the run's owner gave the agent. `Wardrik.AgentDirectory` finds the
      agent by that name. The agent makes the call itself, without its model, with its own tools,
      accounts and policy. See `WardrikCore.ask/3`.
    * The agent's policy decides the call. A call that a rule of the policy allows runs. A call
      that no rule allows waits for a person to approve it, so a
      workflow never runs a tool that nobody allowed. The run waits while the call does, within
      the step's timeout. A refused call fails the step.
    * Each value under `with` may hold expressions. A value that is one expression and nothing
      else keeps the expression's value, such as a number, a list or a map. Lists and maps may
      hold expressions too.
    * The step has one output, `result`, the tool's answer. An answer in JSON is text, so read it
      with `fromJSON(steps.issue.outputs.result)`.
  """

  @behaviour Wardrik.Workflow.Action

  alias Wardrik.Expression.Template
  alias Wardrik.Workflow.Attempt
  alias Wardrik.Workflow.Result
  alias Wardrik.Workflows.Asks

  @enforce_keys [:tool, :agent, :with]
  defstruct @enforce_keys

  @type value() ::
          Template.t() | number() | boolean() | nil | [value()] | %{String.t() => value()}

  @type t() :: %__MODULE__{
          tool: String.t(),
          agent: String.t(),
          with: %{String.t() => value()}
        }

  @impl Wardrik.Workflow.Action
  def keys, do: ["uses", "agent", "with"]

  @impl Wardrik.Workflow.Action
  def decode(fields, opts) do
    where = Keyword.fetch!(opts, :at)
    contexts = Keyword.fetch!(opts, :contexts)

    with {:ok, tool} <- fetch_tool(fields, where),
         {:ok, agent} <- fetch_agent(fields, where),
         {:ok, arguments} <- fetch_with(fields, contexts, where),
         do: {:ok, %__MODULE__{tool: tool, agent: agent, with: arguments}}
  end

  @impl Wardrik.Workflow.Action
  def run(%__MODULE__{} = call, %Attempt{} = attempt) do
    case evaluate(call.with, attempt.contexts) do
      {:ok, arguments} -> make(call, attempt, arguments)
      {:error, why} -> Result.failure("The tool's arguments couldn't be written: #{why}")
    end
  end

  defp make(call, attempt, arguments) do
    case Asks.call(attempt, call.agent, call.tool, arguments) do
      {:ok, result} ->
        %Result{status: :success, outputs: %{"result" => result}, log: describe(result)}

      {:error, why} ->
        Result.failure(why)
    end
  end

  defp describe(result) when is_binary(result), do: result
  defp describe(result), do: JSON.encode!(result)

  @doc "Returns the templates in a step's `with`, wherever they are."
  @spec templates(t()) :: [Template.t()]
  def templates(%__MODULE__{with: arguments}), do: find_templates(arguments)

  defp find_templates(%Template{} = template), do: [template]
  defp find_templates(map) when is_map(map), do: find_templates(Map.values(map))
  defp find_templates(list) when is_list(list), do: Enum.flat_map(list, &find_templates/1)
  defp find_templates(_value), do: []

  defp evaluate(%Template{} = template, contexts), do: Template.evaluate(template, contexts)

  defp evaluate(map, contexts) when is_map(map) do
    map
    |> Enum.to_list()
    |> evaluate_all(contexts)
    |> keep_map()
  end

  defp evaluate(list, contexts) when is_list(list), do: evaluate_all(list, contexts)
  defp evaluate(value, _contexts), do: {:ok, value}

  defp evaluate_all(values, contexts) do
    values
    |> Enum.reduce_while({:ok, []}, &evaluate_one(&1, &2, contexts))
    |> reverse_evaluated()
  end

  defp evaluate_one({key, value}, {:ok, done}, contexts) do
    case evaluate(value, contexts) do
      {:ok, evaluated} -> {:cont, {:ok, [{key, evaluated} | done]}}
      error -> {:halt, error}
    end
  end

  defp evaluate_one(value, {:ok, done}, contexts) do
    case evaluate(value, contexts) do
      {:ok, evaluated} -> {:cont, {:ok, [evaluated | done]}}
      error -> {:halt, error}
    end
  end

  defp reverse_evaluated({:ok, done}), do: {:ok, Enum.reverse(done)}
  defp reverse_evaluated(error), do: error

  defp keep_map({:ok, pairs}), do: {:ok, Map.new(pairs)}
  defp keep_map(error), do: error

  defp fetch_tool(%{"uses" => "tool/" <> tool}, _where) when tool != "", do: {:ok, tool}

  defp fetch_tool(_fields, where),
    do:
      {:error,
       "#{where}: uses names a tool in the form tool/NAME, such as tool/github/create_issue"}

  defp fetch_agent(%{"agent" => agent}, _where) when is_binary(agent) and agent != "",
    do: {:ok, agent}

  defp fetch_agent(_fields, where),
    do: {:error, "#{where}: a tool step names the agent whose tool it calls in agent: NAME"}

  defp fetch_with(fields, contexts, where) do
    case Map.get(fields, "with", %{}) do
      arguments when is_map(arguments) -> parse(arguments, contexts, "#{where}.with")
      _other -> {:error, "#{where}: with is a map of the tool's arguments"}
    end
  end

  defp parse(text, contexts, where) when is_binary(text) do
    case Template.parse(text, contexts) do
      {:ok, template} -> {:ok, template}
      {:error, why} -> {:error, "#{where} doesn't read: #{why}"}
    end
  end

  defp parse(map, contexts, where) when is_map(map) do
    map
    |> Enum.to_list()
    |> parse_all(contexts, where)
    |> keep_map()
  end

  defp parse(list, contexts, where) when is_list(list), do: parse_all(list, contexts, where)
  defp parse(value, _contexts, _where), do: {:ok, value}

  defp parse_all(values, contexts, where) do
    values
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, &parse_one(&1, &2, contexts, where))
    |> reverse_evaluated()
  end

  defp parse_one({{key, value}, _index}, {:ok, done}, contexts, where) do
    case parse(value, contexts, "#{where}.#{key}") do
      {:ok, parsed} -> {:cont, {:ok, [{to_string(key), parsed} | done]}}
      error -> {:halt, error}
    end
  end

  defp parse_one({value, index}, {:ok, done}, contexts, where) do
    case parse(value, contexts, "#{where}[#{index}]") do
      {:ok, parsed} -> {:cont, {:ok, [parsed | done]}}
      error -> {:halt, error}
    end
  end
end
