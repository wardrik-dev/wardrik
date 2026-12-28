defmodule Wardrik.Operations.Triggers do
  @moduledoc false

  alias Wardrik.Definitions
  alias Wardrik.Error
  alias Wardrik.Operations.Changes
  alias Wardrik.Operations.Running
  alias Wardrik.Operations.Snapshot
  alias Wardrik.Reason
  alias Wardrik.Scope
  alias Wardrik.Triggers.Trigger

  require Logger

  @doc """
  Sets one of the agent's triggers, and saves it in the agent's definition. Returns the trigger
  with `"next_at"`, its next run in its time zone, if it has one.
  """
  @spec set(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def set(%Scope{wardrik: wardrik} = scope, %{"agent" => id, "trigger" => name} = input) do
    fields =
      input
      |> Map.drop(["agent", "trigger"])
      |> Map.put("name", name)

    with {:ok, definition} <- Running.definition(wardrik, id),
         :ok <- Wardrik.Resolution.trigger(wardrik, definition, fields, 1),
         {:ok, trigger} <- set_trigger(wardrik, id, definition, fields),
         :ok <- save(wardrik, id, Map.put(definition, "triggers", replace(definition, fields))) do
      Changes.record(scope,
        type: "trigger.set",
        agent: id,
        data: %{"trigger" => %{"name" => name}}
      )

      {:ok, next(wardrik, id, trigger)}
    end
  end

  @doc "Removes one of the agent's triggers. Returns the removed trigger."
  @spec remove(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def remove(%Scope{wardrik: wardrik} = scope, %{"agent" => id, "trigger" => name}) do
    with {:ok, definition} <- Running.definition(wardrik, id),
         {:ok, trigger} <- keep(wardrik, id, name),
         :ok <- handle_remove(wardrik, id, name),
         :ok <- save(wardrik, id, Map.put(definition, "triggers", without(definition, name))) do
      Changes.record(scope,
        type: "trigger.removed",
        agent: id,
        data: %{"trigger" => %{"name" => name}}
      )

      {:ok, Trigger.encode(trigger)}
    end
  end

  @doc """
  Pauses one of the agent's triggers. Returns the trigger with `"paused"`: when and why it was
  paused. Pausing a paused trigger changes nothing.
  """
  @spec pause(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def pause(%Scope{wardrik: wardrik} = scope, %{"agent" => id, "trigger" => name}) do
    triggers = Wardrik.triggers(wardrik)

    with {:ok, trigger} <- keep(wardrik, id, name),
         {:ok, changed?} <-
           triggers
           |> Wardrik.Triggers.pause(agent_id: id, name: name)
           |> handle_change(id, name) do
      if changed?,
        do:
          record_state(wardrik, {"trigger.paused", id, name},
            data: %{"reason" => "requested"},
            actor: scope.principal
          )

      {:ok, put_paused(wardrik, id, trigger)}
    end
  end

  @doc """
  Resumes one of the agent's paused triggers. Returns the trigger with its next run, in
  `"next_at"`. Resuming a trigger that isn't paused changes nothing.
  """
  @spec resume(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def resume(%Scope{wardrik: wardrik} = scope, %{"agent" => id, "trigger" => name}) do
    triggers = Wardrik.triggers(wardrik)

    with {:ok, trigger} <- keep(wardrik, id, name),
         {:ok, changed?} <-
           triggers
           |> Wardrik.Triggers.resume(agent_id: id, name: name)
           |> handle_change(id, name) do
      if changed?,
        do: record_state(wardrik, {"trigger.resumed", id, name}, actor: scope.principal)

      {:ok, next(wardrik, id, trigger)}
    end
  end

  @doc """
  Records that the agent's trigger `name` was paused or resumed, with the type `type`, in the audit
  and in the agent's own events, where listeners to the agent read it.

  ## Options

    * `:data` - more of the event's data, such as its `"reason"`.
    * `:actor` - the principal who changed it, for the audit. `nil` when Wardrik did.
  """
  @spec record_state(Wardrik.t(), {String.t(), String.t(), String.t()}, keyword()) :: :ok
  def record_state(wardrik, {type, id, name}, opts) do
    events = Wardrik.events(wardrik)
    subject = Wardrik.EventLog.CloudEvent.subject(id)

    data =
      opts
      |> Keyword.get(:data, %{})
      |> Map.merge(%{"agent" => %{"id" => id}, "trigger" => %{"name" => name}})

    :ok = Wardrik.EventLog.record(events, {type, subject, data}, actor: opts[:actor])
    Wardrik.EventLog.append(events, {id, nil}, {type, "triggers/" <> name, data})
  end

  @doc """
  Removes a trigger that won't run again from the agent and its definition. A failure is logged:
  the trigger stays listed, and never runs.
  """
  @spec remove_ended(Wardrik.t(), String.t(), String.t()) :: :ok
  def remove_ended(wardrik, id, name) do
    with {:ok, definition} <- Running.definition(wardrik, id),
         :ok <- handle_remove(wardrik, id, name),
         :ok <- save(wardrik, id, Map.put(definition, "triggers", without(definition, name))) do
      :ok
    else
      {:error, error} ->
        Logger.warning("#{id}'s trigger #{name} ran, and stays listed: #{error.message}")
    end
  end

  @doc "Passes a webhook request to the agent's trigger. The trigger checks the request first."
  @spec deliver(Scope.t(), map()) :: {:ok, nil} | {:error, Error.t()}
  def deliver(%Scope{wardrik: wardrik}, %{"agent" => id, "trigger" => name} = input) do
    request = %{
      body: input["body"],
      headers:
        Map.new(input["headers"], fn {header, value} -> {String.downcase(header), value} end),
      path_secret: input["secret"]
    }

    delivery = [agent_id: id, name: name, request: request]

    triggers = Wardrik.triggers(wardrik)

    case Wardrik.Triggers.deliver(triggers, delivery) do
      :ok ->
        {:ok, nil}

      {:error, :not_found} ->
        {:error, Error.new(:not_found, "There's no trigger #{name} of #{id}.")}

      {:error, :paused} ->
        {:error,
         Error.new(:unavailable, "#{id}'s trigger #{name} is paused; send it again later.")}

      {:error, reason} ->
        {:error,
         Error.new(:unavailable, "#{id} can't be asked now (#{reason}); send it again later.")}
    end
  end

  # The next run reads in the trigger's zone, so whoever set it sees the time they meant.
  defp next(wardrik, id, trigger) do
    encoded = Trigger.encode(trigger)
    triggers = Wardrik.triggers(wardrik)
    scheduled = Wardrik.Triggers.list(triggers, id)

    case Enum.find(scheduled, fn {listed, _next_at} -> listed.name == trigger.name end) do
      {_listed, %DateTime{} = next_at} ->
        local =
          next_at
          |> DateTime.truncate(:second)
          |> DateTime.shift_zone!(trigger.timezone, Tz.TimeZoneDatabase)

        Map.put(encoded, "next_at", DateTime.to_iso8601(local))

      _unscheduled ->
        encoded
    end
  end

  defp handle_change(:ok, _id, _name), do: {:ok, true}
  defp handle_change(:unchanged, _id, _name), do: {:ok, false}

  defp handle_change({:error, :not_found}, id, name),
    do: {:error, Error.new(:not_found, "There's no trigger #{name} of #{id}.")}

  defp handle_change({:error, why}, _id, _name) when is_binary(why),
    do: {:error, Error.new(:invalid_request, "The trigger doesn't read: #{why}.")}

  defp handle_change({:error, reason}, id, _name), do: log_unsaved(id, reason)

  defp put_paused(wardrik, id, trigger) do
    encoded = Trigger.encode(trigger)

    wardrik
    |> Snapshot.pauses(id)
    |> Map.fetch(trigger.name)
    |> case do
      {:ok, paused} -> Map.put(encoded, "paused", paused)
      :error -> encoded
    end
  end

  defp set_trigger(wardrik, id, definition, fields) do
    triggers = Wardrik.triggers(wardrik)
    zone = Wardrik.Resolution.timezone(wardrik, definition)

    case Wardrik.Triggers.set(triggers, id, fields, timezone: zone) do
      {:ok, trigger} ->
        {:ok, trigger}

      {:error, why} when is_binary(why) ->
        {:error, Error.new(:invalid_request, "The trigger doesn't read: #{why}.")}

      {:error, reason} ->
        log_unsaved(id, reason)
    end
  end

  defp handle_remove(wardrik, id, name) do
    triggers = Wardrik.triggers(wardrik)

    case Wardrik.Triggers.remove(triggers, agent_id: id, name: name) do
      :ok ->
        :ok

      {:error, :not_found} ->
        {:error, Error.new(:not_found, "There's no trigger #{name} of #{id}.")}

      {:error, reason} ->
        log_unsaved(id, reason)
    end
  end

  defp save(wardrik, id, definition) do
    case Definitions.put(wardrik, id, definition) do
      :ok -> :ok
      {:error, reason} -> log_unsaved(id, reason)
    end
  end

  defp log_unsaved(id, reason),
    do:
      {:error,
       Error.new(
         :unavailable,
         "#{id}'s triggers weren't saved: #{Reason.message(reason)}. Try again."
       )}

  defp keep(wardrik, id, name) do
    triggers = Wardrik.triggers(wardrik)
    scheduled = Wardrik.Triggers.list(triggers, id)

    case Enum.find(scheduled, fn {trigger, _next_at} -> trigger.name == name end) do
      {trigger, _next_at} -> {:ok, trigger}
      nil -> {:error, Error.new(:not_found, "There's no trigger #{name} of #{id}.")}
    end
  end

  defp replace(definition, %{"name" => name} = fields) do
    triggers = Map.get(definition, "triggers", [])

    if Enum.any?(triggers, &(&1["name"] == name)),
      do: Enum.map(triggers, &if(&1["name"] == name, do: fields, else: &1)),
      else: triggers ++ [fields]
  end

  defp without(definition, name) do
    definition
    |> Map.get("triggers", [])
    |> Enum.reject(&(&1["name"] == name))
  end
end
