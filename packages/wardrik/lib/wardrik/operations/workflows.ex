defmodule Wardrik.Operations.Workflows do
  @moduledoc false

  @behaviour Wardrik.Owned
  @behaviour Wardrik.Format

  alias Wardrik.Error
  alias Wardrik.Operations.Changes
  alias Wardrik.Operations.WorkflowRuns
  alias Wardrik.Owned
  alias Wardrik.Scope
  alias Wardrik.Workflow
  alias Wardrik.Workflows.Engine

  @impl Wardrik.Owned
  def kind, do: "workflows"

  @impl Wardrik.Format
  def version, do: 1

  @impl Wardrik.Format
  def dump(%{owner: owner, name: name, workflow: workflow}),
    do: %{"owner" => owner, "name" => name, "workflow" => workflow}

  @impl Wardrik.Format
  def load(1, %{"owner" => owner, "name" => name, "workflow" => workflow}),
    do: {:ok, build(owner, name, workflow)}

  @doc """
  Lists the owner's workflows. The deployment's include those Wardrik's `:workflows` option names.
  """
  @spec list(Scope.t(), map()) :: {:ok, map()}
  def list(%Scope{wardrik: wardrik}, %{"owner" => owner}) do
    declared = if owner == Owned.deployment(), do: list_declared(wardrik), else: []

    saved =
      wardrik
      |> Owned.own(__MODULE__, owner)
      |> Enum.map(&show(&1, "runtime"))

    {:ok, %{"workflows" => declared ++ saved}}
  end

  @doc "Returns the owner's workflow `\"name\"`."
  @spec get(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def get(%Scope{wardrik: wardrik}, %{"owner" => owner, "name" => name}) do
    with {:ok, workflow, source} <- fetch(wardrik, owner, name),
         do: {:ok, show(workflow, source)}
  end

  @doc """
  Checks whether the owner can save the workflow `"workflow"` as `"name"`, without saving it.
  """
  @spec check(Scope.t(), map()) :: {:ok, map()}
  def check(%Scope{wardrik: wardrik}, %{"name" => name, "workflow" => fields}) do
    case validate(wardrik, name, fields) do
      {:ok, _fields} -> {:ok, %{"valid" => true}}
      {:error, %Error{message: message}} -> {:ok, %{"valid" => false, "problem" => message}}
    end
  end

  @doc """
  Creates the owner's workflow `"name"`, or replaces it. Runs that already started keep the
  version they started with.
  """
  @spec put(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def put(%Scope{wardrik: wardrik} = scope, %{
        "owner" => owner,
        "name" => name,
        "workflow" => fields
      }) do
    with {:ok, fields} <- validate(wardrik, name, fields),
         workflow = build(owner, name, fields),
         :ok <- Owned.put(wardrik, __MODULE__, workflow) do
      record(scope, "workflow.saved", workflow)
      {:ok, show(workflow, "runtime")}
    end
  end

  @doc "Removes one of the owner's workflows. Its runs are kept. Returns it as it was."
  @spec remove(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def remove(%Scope{wardrik: wardrik} = scope, %{"owner" => owner, "name" => name}) do
    case Owned.get(wardrik, __MODULE__, Owned.reference(owner, name)) do
      nil ->
        refuse_removal(wardrik, owner, name)

      workflow ->
        :ok = Owned.delete(wardrik, __MODULE__, owner, name)
        record(scope, "workflow.removed", workflow)
        {:ok, show(workflow, "runtime")}
    end
  end

  @doc """
  Starts a run of the owner's workflow `"name"` with `"inputs"`, for the scope's principal.
  """
  @spec run(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def run(%Scope{wardrik: wardrik} = scope, %{"owner" => owner, "name" => name} = input) do
    inputs = Map.get(input, "inputs", %{})

    with {:ok, workflow, _source} <- fetch(wardrik, owner, name),
         {:ok, run} <- Engine.start(scope, workflow.workflow, owner: owner, inputs: inputs),
         do: {:ok, WorkflowRuns.show(run)}
  end

  @doc """
  Reads the fields of the workflow `name` for Wardrik's `:workflows` option, with the name filled
  in. Raises if they don't read.
  """
  @spec declare!(String.t(), map()) :: map()
  def declare!(name, fields) do
    case decode(Wardrik.Type.json(fields), name) do
      {:ok, fields} -> fields
      {:error, %Error{message: message}} -> raise ArgumentError, message
    end
  end

  defp fetch(wardrik, owner, name) do
    declared = owner == Owned.deployment() and Map.has_key?(wardrik.workflows, name)

    case Owned.get(wardrik, __MODULE__, Owned.reference(owner, name)) do
      _saved when declared -> {:ok, declare(wardrik, name), "config"}
      nil -> {:error, Error.new(:not_found, "#{owner} has no workflow #{name}.")}
      workflow -> {:ok, workflow, "runtime"}
    end
  end

  defp list_declared(wardrik) do
    wardrik.workflows
    |> Map.keys()
    |> Enum.sort()
    |> Enum.map(&show(declare(wardrik, &1), "config"))
  end

  defp declare(wardrik, name),
    do: build(Owned.deployment(), name, Map.fetch!(wardrik.workflows, name))

  defp build(owner, name, workflow), do: %{owner: owner, name: name, workflow: workflow}

  defp show(%{owner: owner, name: name, workflow: workflow}, source),
    do: %{"owner" => owner, "name" => name, "source" => source, "workflow" => workflow}

  defp validate(wardrik, name, fields) do
    with :ok <- check_undeclared(wardrik, name), do: decode(fields, name)
  end

  defp decode(fields, name) do
    with {:ok, fields} <- name_fields(fields, name),
         {:ok, _workflow} <- read(fields),
         do: {:ok, fields}
  end

  defp name_fields(fields, name) do
    case Map.get(fields, "name", name) do
      ^name ->
        {:ok, Map.put(fields, "name", name)}

      other ->
        {:error,
         Error.new(
           :invalid_request,
           "The workflow's name is #{other}, but it's saved as #{name}. Leave name out, or " <>
             "make the two the same."
         )}
    end
  end

  defp read(fields) do
    case Workflow.decode(fields) do
      {:ok, workflow} ->
        {:ok, workflow}

      {:error, message} ->
        {:error, Error.new(:invalid_request, "The workflow doesn't read: #{message}")}
    end
  end

  defp check_undeclared(wardrik, name) do
    if Map.has_key?(wardrik.workflows, name),
      do:
        {:error,
         Error.new(
           :conflict,
           "#{name} comes from the deployment's configuration, and can be changed only there. " <>
             "To save your version, use a new name, such as #{name}-2."
         )},
      else: :ok
  end

  defp refuse_removal(wardrik, owner, name) do
    if owner == Owned.deployment() and Map.has_key?(wardrik.workflows, name),
      do:
        {:error,
         Error.new(
           :invalid_request,
           "#{name} comes from the deployment's configuration. To remove it, remove it there."
         )},
      else: {:error, Error.new(:not_found, "#{owner} has no workflow #{name}.")}
  end

  defp record(scope, type, %{owner: owner, name: name}) do
    Changes.record_deployment(scope,
      type: type,
      subject: "workflows/" <> name,
      data: %{"workflow" => %{"name" => name}, "owner" => owner}
    )
  end
end
