defmodule Wardrik.Operations.Policies do
  @moduledoc false

  alias Wardrik.DecisionLog
  alias Wardrik.Error
  alias Wardrik.Operations.Running
  alias Wardrik.Operations.Snapshot
  alias Wardrik.Policy.Recorded
  alias Wardrik.Policy.Replay.Change
  alias Wardrik.Resolution
  alias Wardrik.Setup

  @doc """
  Decides the agent's recorded tool calls again, with its policy `"name"` replaced by `"policy"`.
  Reads up to `"limit"` of the newest calls.

  `"name"` is the policy that the agent's definition names. The agent is resolved as it is when it
  starts, with the edited policy in place of the named one. Each call is held to the same policies
  that a live call meets.
  """
  @spec replay(Wardrik.Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def replay(%Wardrik.Scope{wardrik: wardrik}, %{"name" => name, "policy" => fields} = input) do
    {agent, _conversation} = key = Running.key(input)

    with :ok <- Snapshot.check_known(wardrik, key),
         {:ok, definition} <- Running.definition(wardrik, agent),
         :ok <- check_named(definition, name),
         {:ok, edited} <- decode_policy(fields, name),
         {:ok, opts} <-
           Resolution.resolve(wardrik, agent, definition, policies: %{name => edited}) do
      policies = Setup.governing(wardrik, opts[:policy])
      events = Wardrik.events(wardrik)
      view_opts = for {"limit", limit} <- input, do: {:limit, limit}
      {decisions, _cursor} = Wardrik.EventLog.view(events, key, DecisionLog, view_opts)
      replay = Wardrik.Policy.replay(policies, decisions.calls)
      {:ok, render(replay, decisions.skipped)}
    end
  end

  defp check_named(%{"policy" => name}, name), do: :ok

  defp check_named(_definition, name),
    do:
      {:error,
       Error.new(:invalid_request, "The agent's definition doesn't name the policy #{name}.")}

  defp decode_policy(fields, name) do
    case Wardrik.Policy.decode(fields, name: name) do
      {:ok, policy} ->
        {:ok, policy}

      {:error, message} ->
        {:error, Error.new(:invalid_request, "The policy doesn't read: #{message}")}
    end
  end

  defp render(replay, skipped) do
    %{
      "changed" => Enum.map(replay.changed, &render_change/1),
      "unchanged" => replay.unchanged,
      "unanswered" => Enum.map(replay.unanswered, &render_call/1),
      "skipped" => skipped
    }
  end

  defp render_change(%Change{recorded: recorded, decision: decision}) do
    replayed = render_decision(decision)

    recorded
    |> render_call()
    |> Map.put("replayed", replayed)
  end

  defp render_call(%Recorded{} = recorded) do
    decision = render_decision(recorded.decision)

    %{
      "tool" => recorded.name,
      "call_id" => recorded.id,
      "time" => recorded.time,
      "decision" => decision,
      "truncated" => recorded.truncated
    }
  end

  defp render_decision(decision) do
    decision
    |> Map.take([:effect, :cause, :message, :rule, :policy])
    |> Map.reject(fn {_field, value} -> is_nil(value) end)
    |> Wardrik.JSON.json()
  end
end
