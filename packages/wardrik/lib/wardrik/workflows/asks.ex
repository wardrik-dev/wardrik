defmodule Wardrik.Workflows.Asks do
  @moduledoc false

  alias Wardrik.Workflow.Attempt
  alias Wardrik.Workflows.Records

  @ended ["wardrik.run.completed", "wardrik.run.failed", "wardrik.run.cancelled"]

  @typedoc ~s(Tokens and cost in `"input_tokens"`, `"output_tokens"` and `"micro_usd"`.)
  @type usage() :: %{String.t() => non_neg_integer()}

  @doc """
  Asks the agent that the run's owner calls `name` in the attempt's own conversation, and waits for
  its answer. `Wardrik.AgentDirectory` finds the agent by `name`. Asking again with the
  same attempt waits for the same answer, so a step that restarts doesn't ask twice.

  Returns the answer, or why there is none, with the tokens and cost of the agent's runs in the
  attempt's conversation, its subagents' included. The usage is `nil` when no agent was asked.
  """
  @spec ask(Attempt.t(), String.t(), String.t()) ::
          {:ok, String.t(), usage() | nil} | {:error, String.t(), usage() | nil}
  def ask(%Attempt{} = attempt, name, prompt) do
    wardrik = Wardrik.Instance.fetch!(attempt.scope.wardrik)

    request = %Wardrik.AgentDirectory.Request{owner: attempt.owner, name: name}

    case find_agent(wardrik, request) do
      {:ok, agent} -> ask_agent(attempt, agent, prompt)
      {:error, why} -> {:error, why, nil}
    end
  end

  defp ask_agent(attempt, agent, prompt) do
    case send_message(attempt, agent, %{"content" => prompt}) do
      {:ok, log, cursor} -> wait(attempt, log, cursor)
      {:error, why} -> {:error, why, nil}
    end
  end

  @doc """
  Has the agent that the run's owner calls `name` call its tool `tool` with `arguments` itself,
  in the attempt's own conversation, and waits for the call to end. Calling again with the same
  attempt waits for the same call.

  Returns the tool's answer, or why there is none: the call failed, was refused, or the agent
  couldn't make it.
  """
  @spec call(Attempt.t(), String.t(), String.t(), map()) :: {:ok, term()} | {:error, String.t()}
  def call(%Attempt{} = attempt, name, tool, arguments) do
    wardrik = Wardrik.Instance.fetch!(attempt.scope.wardrik)
    request = %Wardrik.AgentDirectory.Request{owner: attempt.owner, name: name}
    message = %{"call" => %{"tool" => tool, "arguments" => arguments}}

    with {:ok, agent} <- find_agent(wardrik, request),
         {:ok, log, cursor} <- send_message(attempt, agent, message),
         {:ok, _text, _usage} <- wait(attempt, log, cursor) do
      read_call(wardrik, log, tool)
    else
      {:error, why, _usage} -> {:error, why}
      {:error, why} -> {:error, why}
    end
  end

  defp find_agent(wardrik, request) do
    case Wardrik.AgentDirectory.find(wardrik, request) do
      {:ok, agent} -> {:ok, agent}
      :error -> {:error, "#{request.owner} has no agent called #{request.name}."}
    end
  end

  defp send_message(attempt, agent, message) do
    conversation = conversation(attempt)

    input =
      Map.merge(message, %{
        "agent" => agent,
        "conversation" => conversation,
        "id" => message_id(attempt)
      })

    case Wardrik.run(attempt.scope, "agent.ask", input) do
      {:ok, %{"message" => %{"cursor" => cursor}}} ->
        {:ok, {agent, conversation}, cursor}

      {:error, %Wardrik.Error{message: message}} ->
        {:error, "#{agent} couldn't be asked: #{message}"}
    end
  end

  defp read_call(wardrik, log, tool) do
    {timeline, _cursor} =
      wardrik
      |> Wardrik.events()
      |> Wardrik.EventLog.view(log, Wardrik.EventLog.Timeline)

    timeline
    |> Wardrik.EventLog.Timeline.items()
    |> Enum.flat_map(&Map.get(&1, :steps, []))
    |> Enum.filter(&(&1.type == :tool))
    |> List.last()
    |> conclude_call(tool)
  end

  defp conclude_call(%{status: :ok, result: result}, _tool), do: {:ok, result}

  defp conclude_call(%{status: :denied, error: why}, tool),
    do: {:error, "The call to #{tool} was refused: #{why}"}

  defp conclude_call(%{error: why}, tool), do: {:error, "The call to #{tool} failed: #{why}"}
  defp conclude_call(nil, tool), do: {:error, "The agent didn't call #{tool}."}

  @doc "Returns the outputs the agent gave the attempt with `workflow_result`."
  @spec fetch_result(Attempt.t()) :: {:ok, map()} | {:error, String.t()}
  def fetch_result(%Attempt{} = attempt) do
    wardrik = Wardrik.Instance.fetch!(attempt.scope.wardrik)

    case Records.get_result(wardrik, attempt.key) do
      %{} = outputs -> {:ok, outputs}
      nil -> {:error, "The agent answered without giving the step's outputs."}
    end
  end

  @doc "Returns the conversation that an attempt's agent step asks in."
  @spec conversation(Attempt.t()) :: String.t()
  def conversation(%Attempt{key: key}), do: "workflow." <> String.replace(key, "/", ".")

  defp message_id(%Attempt{key: key}) do
    digest =
      :sha256
      |> :crypto.hash(key)
      |> binary_part(0, 12)
      |> Base.url_encode64(padding: false)

    "msg_wf" <> digest
  end

  defp wait(attempt, log, cursor) do
    events =
      attempt.scope.wardrik
      |> Wardrik.Instance.fetch!()
      |> Wardrik.events()

    {:ok, stream} = Wardrik.EventLog.stream(events, [log], after: cursor, types: @ended)
    waiter = Task.async(fn -> Enum.find(stream, &ended?/1) end)

    {status, text} =
      case Task.yield(waiter, attempt.timeout) || Task.shutdown(waiter, :brutal_kill) do
        {:ok, {event, _cursor}} -> read_answer(event)
        nil -> {:error, "The agent didn't answer within the step's timeout."}
      end

    {status, text, read_usage(events, log)}
  end

  defp read_usage(events, log) do
    {runs, _cursor} = Wardrik.EventLog.view(events, log, Wardrik.EventLog.Runs)
    totals = Wardrik.EventLog.Runs.totals(runs)

    %{
      "input_tokens" => totals.input_tokens,
      "output_tokens" => totals.output_tokens,
      "micro_usd" => totals.cost_micro_usd
    }
  end

  defp ended?({%{"type" => type}, _cursor}), do: type in @ended

  defp read_answer(%{"type" => "wardrik.run.completed", "data" => data}),
    do: {:ok, Wardrik.Reply.text(data["messages"])}

  defp read_answer(%{"type" => "wardrik.run.failed", "data" => data}),
    do: {:error, "The agent's run failed: #{data["error"]["message"]}"}

  defp read_answer(%{"type" => "wardrik.run.cancelled"}),
    do: {:error, "The agent's run was cancelled before it answered."}
end
