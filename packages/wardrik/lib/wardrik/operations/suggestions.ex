defmodule Wardrik.Operations.Suggestions do
  @moduledoc false

  @behaviour Wardrik.Owned
  @behaviour Wardrik.Format

  alias Wardrik.Catalog
  alias Wardrik.Error
  alias Wardrik.Operations.Changes
  alias Wardrik.Operations.Dispatch
  alias Wardrik.Owned
  alias Wardrik.Scope

  @impl Wardrik.Owned
  def kind, do: "suggestions"

  @impl Wardrik.Format
  def version, do: 1

  @impl Wardrik.Format
  def dump(suggestion) do
    %{
      "owner" => suggestion.owner,
      "name" => suggestion.name,
      "made_by" => suggestion.made_by,
      "title" => suggestion.title,
      "reason" => suggestion.reason,
      "steps" => suggestion.steps,
      "status" => Atom.to_string(suggestion.status),
      "note" => suggestion.note,
      "made_at" => DateTime.to_iso8601(suggestion.made_at),
      "decided_at" => dump_time(suggestion.decided_at),
      "decided_by" => suggestion.decided_by
    }
  end

  @impl Wardrik.Format
  def load(1, record) do
    {:ok, made_at, 0} = DateTime.from_iso8601(record["made_at"])

    {:ok,
     %{
       owner: record["owner"],
       name: record["name"],
       made_by: record["made_by"],
       title: record["title"],
       reason: record["reason"],
       steps: record["steps"],
       status: String.to_existing_atom(record["status"]),
       note: record["note"],
       made_at: made_at,
       decided_at: load_time(record["decided_at"]),
       decided_by: record["decided_by"]
     }}
  end

  defp dump_time(nil), do: nil
  defp dump_time(time), do: DateTime.to_iso8601(time)

  defp load_time(nil), do: nil

  defp load_time(text) do
    {:ok, time, 0} = DateTime.from_iso8601(text)
    time
  end

  @doc ~s(Lists the owner's suggestions, newest first, with only those of `"status"` or `"made_by"`.)
  @spec list(Scope.t(), map()) :: {:ok, map()}
  def list(%Scope{wardrik: wardrik}, %{"owner" => owner} = input) do
    suggestions =
      wardrik
      |> Owned.own(__MODULE__, owner)
      |> Enum.filter(&matches?(&1, input))
      |> Enum.sort_by(& &1.made_at, {:desc, DateTime})
      |> Enum.map(&show/1)

    {:ok, %{"suggestions" => suggestions}}
  end

  defp matches?(suggestion, input) do
    Enum.all?(input, fn
      {"status", status} -> Atom.to_string(suggestion.status) == status
      {"made_by", made_by} -> suggestion.made_by == made_by
      _other -> true
    end)
  end

  @doc ~s(Returns the owner's suggestion `"name"`.)
  @spec get(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def get(%Scope{wardrik: wardrik}, %{"owner" => owner, "name" => name}) do
    with {:ok, suggestion} <- fetch(wardrik, owner, name), do: {:ok, show(suggestion)}
  end

  @doc """
  Makes the owner's suggestion `"name"`, or replaces it while it is open. The scope's principal, or
  the agent that acts for it, makes it.
  """
  @spec put(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def put(%Scope{} = scope, input) do
    made_by = maker(scope)

    fields =
      input
      |> Map.take(~w(owner name title reason steps))
      |> Map.put("made_by", made_by)

    with {:ok, suggestion} <- make(scope, fields), do: {:ok, show(suggestion)}
  end

  defp maker(%Scope{actor: {:agent, id}}), do: id
  defp maker(%Scope{principal: principal}), do: principal.id

  @doc """
  Makes the suggestion that `fields` describe: `"owner"`, `"name"`, `"title"`, `"reason"`,
  `"steps"` and `"made_by"`. Each step names an operation and its input. The steps must name operations that
  exist, with input they take. Whoever accepts the suggestion needs the right to run each step.

  Returns a conflict when the suggestion was declined or decided already, or when `"made_by"` has
  as many open suggestions as Wardrik's `:open_suggestions` option allows.
  """
  @spec make(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def make(%Scope{wardrik: wardrik} = scope, fields) do
    suggestion = build(fields)

    with :ok <- check_open(wardrik, suggestion),
         :ok <- check_room(wardrik, suggestion),
         :ok <- check_steps(suggestion.steps),
         :ok <- Owned.put(wardrik, __MODULE__, suggestion) do
      record(scope, "suggestion.made", suggestion)
      {:ok, suggestion}
    end
  end

  defp build(fields) do
    %{
      owner: fields["owner"],
      name: fields["name"],
      made_by: fields["made_by"],
      title: fields["title"],
      reason: fields["reason"],
      steps: fields["steps"],
      status: :open,
      note: nil,
      made_at: DateTime.utc_now(),
      decided_at: nil,
      decided_by: nil
    }
  end

  defp check_open(wardrik, %{owner: owner, name: name}) do
    case Owned.get(wardrik, __MODULE__, Owned.reference(owner, name)) do
      nil -> :ok
      %{status: :open} -> :ok
      %{status: :declined, note: note} -> refuse_declined(name, note)
      %{status: status} -> {:error, Error.new(:conflict, "#{name} was #{status} already.")}
    end
  end

  defp refuse_declined(name, nil),
    do: {:error, Error.new(:conflict, "#{name} was declined. Don't suggest it again.")}

  defp refuse_declined(name, note),
    do:
      {:error,
       Error.new(
         :conflict,
         "#{name} was declined, with the note: #{note} Don't suggest it again."
       )}

  defp check_room(wardrik, %{owner: owner, name: name, made_by: made_by}) do
    open =
      wardrik
      |> Owned.own(__MODULE__, owner)
      |> Enum.count(&(&1.status == :open and &1.made_by == made_by and &1.name != name))

    if open < wardrik.open_suggestions,
      do: :ok,
      else:
        {:error,
         Error.new(
           :conflict,
           "#{made_by} has #{open} open suggestions, as many as it may have. Wait until a " <>
             "person accepts or declines one, or replace one by suggesting it again under its name."
         )}
  end

  defp check_steps(steps) do
    steps
    |> Enum.with_index(1)
    |> Enum.find_value(:ok, &check_step/1)
  end

  defp check_step({%{"operation" => id, "input" => input}, index}) do
    case Dispatch.validate(id, input) do
      {:ok, _input} -> nil
      {:error, %Error{message: message}} -> refuse_step(index, id, message)
    end
  end

  defp refuse_step(index, id, message) do
    schema = describe_input(id)

    {:error,
     Error.new(:invalid_request, "Step #{index} (#{id}) doesn't read: #{message}#{schema}")}
  end

  defp describe_input(id) do
    operations = Catalog.new().operations

    case Map.fetch(operations, id) do
      {:ok, {operation, _root}} ->
        " The input has this JSON Schema: " <> JSON.encode!(operation.input)

      :error ->
        ""
    end
  end

  @doc """
  Accepts the owner's open suggestion `"name"`, and runs its steps in order as the scope's
  principal. First, each step is authorized as if the principal ran it, and nothing runs unless
  every step is allowed. If a step fails, the steps after it don't run, the steps before it stay
  done, and the suggestion is marked failed with the reason.
  """
  @spec accept(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def accept(%Scope{wardrik: wardrik} = scope, %{"owner" => owner, "name" => name}) do
    with {:ok, suggestion} <- fetch_open(wardrik, owner, name),
         {:ok, checked} <- authorize_steps(scope, suggestion.steps) do
      checked
      |> run_steps(scope)
      |> decide(scope, suggestion)
    end
  end

  defp authorize_steps(scope, steps) do
    steps
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {step, index}, {:ok, checked} ->
      case Dispatch.check(scope, step["operation"], step["input"]) do
        {:ok, input} -> {:cont, {:ok, [{index, step["operation"], input} | checked]}}
        {:error, error} -> {:halt, {:error, explain_step(error, index, step["operation"])}}
      end
    end)
    |> reverse_checked()
  end

  defp reverse_checked({:ok, checked}), do: {:ok, Enum.reverse(checked)}
  defp reverse_checked(error), do: error

  defp explain_step(%Error{message: message} = error, index, id),
    do: %{error | message: "Step #{index} (#{id}) can't run: #{message}"}

  defp run_steps(checked, scope) do
    Enum.reduce_while(checked, :ok, fn {index, id, input}, :ok ->
      case Dispatch.run(scope, id, input) do
        {:ok, _output} ->
          {:cont, :ok}

        {:error, %Error{message: message}} ->
          {:halt, {:failed, "Step #{index} (#{id}) failed: #{message}"}}
      end
    end)
  end

  defp decide(:ok, scope, suggestion), do: save_decision(scope, suggestion, :accepted, nil)

  defp decide({:failed, note}, scope, suggestion),
    do: save_decision(scope, suggestion, :failed, note)

  @doc ~s(Declines the owner's open suggestion `"name"`, with the person's `"note"`, if any.)
  @spec decline(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def decline(%Scope{wardrik: wardrik} = scope, %{"owner" => owner, "name" => name} = input) do
    with {:ok, suggestion} <- fetch_open(wardrik, owner, name),
         do: save_decision(scope, suggestion, :declined, input["note"])
  end

  defp save_decision(%Scope{wardrik: wardrik} = scope, suggestion, status, note) do
    decided = %{
      suggestion
      | status: status,
        note: note,
        decided_at: DateTime.utc_now(),
        decided_by: scope.principal.id
    }

    with :ok <- Owned.put(wardrik, __MODULE__, decided) do
      record(scope, "suggestion.decided", decided)
      {:ok, show(decided)}
    end
  end

  defp fetch_open(wardrik, owner, name) do
    case fetch(wardrik, owner, name) do
      {:ok, %{status: :open} = suggestion} ->
        {:ok, suggestion}

      {:ok, %{status: status}} ->
        {:error, Error.new(:conflict, "#{owner}'s suggestion #{name} was #{status} already.")}

      error ->
        error
    end
  end

  defp fetch(wardrik, owner, name) do
    case Owned.get(wardrik, __MODULE__, Owned.reference(owner, name)) do
      nil -> {:error, Error.new(:not_found, "#{owner} has no suggestion #{name}.")}
      suggestion -> {:ok, suggestion}
    end
  end

  defp show(suggestion), do: dump(suggestion)

  defp record(scope, type, suggestion) do
    Changes.record_deployment(scope,
      type: type,
      subject: "suggestions/" <> suggestion.name,
      data: %{
        "suggestion" => %{
          "name" => suggestion.name,
          "title" => suggestion.title,
          "status" => Atom.to_string(suggestion.status)
        },
        "owner" => suggestion.owner,
        "made_by" => suggestion.made_by
      }
    )
  end
end
