defmodule Wardrik.Operations.Workflows do
  @moduledoc false

  @behaviour Wardrik.Owned
  @behaviour Wardrik.Format

  alias Wardrik.Error
  alias Wardrik.Instance
  alias Wardrik.Operations.Changes
  alias Wardrik.Operations.WorkflowRuns
  alias Wardrik.Owned
  alias Wardrik.Principal
  alias Wardrik.Scope
  alias Wardrik.Workflow
  alias Wardrik.Workflows.Engine

  @impl Wardrik.Owned
  def kind, do: "workflows"

  @impl Wardrik.Format
  def version, do: 1

  @impl Wardrik.Format
  def dump(%{owner: owner, name: name, workflow: workflow, saved_by: saved_by}),
    do: %{"owner" => owner, "name" => name, "workflow" => workflow, "saved_by" => saved_by}

  @impl Wardrik.Format
  def load(1, %{"owner" => owner, "name" => name, "workflow" => workflow} = record),
    do: {:ok, build(owner, name, workflow, record["saved_by"])}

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
  Checks each secret that the owner's workflow `"name"` reads, and says whether it's found:

    * The signing secret that the workflow's webhook names, as `"use" => "webhook"`. It's found
      only among the secrets of the workflow's owner.
    * Each secret that a job reads as `secrets.NAME`, as `"use" => "steps"`. It's found where
      the deployment's `Wardrik.Keys` finds it for the principal that runs act for: whoever saved
      the workflow last when a schedule or a webhook starts its runs, or else the caller.

  Each check has the `"principal"` it was made for. The values are never returned.
  """
  @spec secrets(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def secrets(%Scope{wardrik: wardrik} = scope, %{"owner" => owner, "name" => name}) do
    with {:ok, entry, _source} <- fetch(wardrik, owner, name),
         {:ok, workflow} <- read(entry.workflow) do
      instance = Instance.fetch!(wardrik)
      principal = choose_actor(scope, entry, workflow)

      checks =
        check_hook_secret(instance, owner, name, workflow) ++
          check_step_secrets(instance, principal, workflow)

      {:ok, %{"secrets" => checks}}
    end
  end

  defp choose_actor(scope, _entry, %Workflow{triggers: []}), do: scope.principal

  defp choose_actor(_scope, entry, _workflow),
    do: %Principal{id: entry.saved_by || Owned.deployment()}

  defp check_hook_secret(instance, owner, name, workflow) do
    case Workflow.name_hook_secret(workflow) do
      nil -> []
      secret -> [check_signing_secret(instance, owner, name, secret)]
    end
  end

  defp check_signing_secret(instance, owner, name, secret) do
    request = %Wardrik.Triggers.Target.Secret{agent: Owned.reference(owner, name), name: secret}
    found = match?({:ok, _value}, Wardrik.Workflows.Triggered.resolve_secret(request, instance))
    %{"name" => secret, "use" => "webhook", "principal" => owner, "found" => found}
  end

  defp check_step_secrets(instance, principal, workflow) do
    workflow
    |> Workflow.list_secrets()
    |> Enum.map(&check_step_secret(instance.key_source, principal, &1))
  end

  defp check_step_secret(keys, principal, name) do
    %{
      "name" => name,
      "use" => "steps",
      "principal" => principal.id,
      "found" => find_key(keys, principal, name)
    }
  end

  defp find_key(nil, _principal, _name), do: false

  defp find_key({module, opts}, principal, name) do
    request = %Wardrik.Keys.Request{name: name, principal: principal}
    match?({:ok, _value}, module.fetch(request, opts))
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
         workflow = build(owner, name, fields, scope.principal.id),
         :ok <- Owned.put(wardrik, __MODULE__, workflow) do
      :ok = sync_triggers(wardrik, owner, name)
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
        :ok = sync_triggers(wardrik, owner, name)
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
  Passes a webhook request to the owner's workflow `"name"`. Its webhook checks the request first,
  then starts a run.
  """
  @spec deliver(Scope.t(), map()) :: {:ok, nil} | {:error, Error.t()}
  def deliver(%Scope{wardrik: wardrik}, %{"owner" => owner, "name" => name} = input) do
    request = %{
      body: input["body"],
      headers:
        Map.new(input["headers"], fn {header, value} -> {String.downcase(header), value} end),
      path_secret: input["secret"]
    }

    delivery = [agent_id: Owned.reference(owner, name), name: "webhook", request: request]

    wardrik
    |> Instance.fetch!()
    |> Engine.triggers()
    |> Wardrik.Triggers.deliver(delivery)
    |> answer_delivery(owner, name)
  end

  defp answer_delivery(:ok, _owner, _name), do: {:ok, nil}

  defp answer_delivery({:error, :not_found}, owner, name),
    do: {:error, Error.new(:not_found, "#{owner} has no workflow #{name} with a webhook.")}

  defp answer_delivery({:error, reason}, owner, name),
    do:
      {:error,
       Error.new(
         :unavailable,
         "#{owner}'s workflow #{name} can't start (#{reason}); send it again later."
       )}

  @doc """
  Starts a run of the workflow at `reference` for its trigger `trigger`. The run acts for whoever
  saved the workflow last, or for the deployment when the workflow comes from Wardrik's
  `:workflows` option. Its start is authorized with actor `{:trigger, reference}`. `body` is a
  webhook request's whole body, or `nil`.
  """
  @spec start_triggered(Wardrik.t(), String.t(), String.t(), String.t() | nil) ::
          {:ok, Wardrik.Workflows.Run.t()} | {:error, Error.t()}
  def start_triggered(wardrik, reference, trigger, body) do
    {owner, name} = Owned.parse_reference(reference)

    with {:ok, entry, _source} <- fetch(wardrik, owner, name),
         {:ok, workflow} <- read(entry.workflow) do
      principal = %Principal{id: entry.saved_by || Owned.deployment()}
      scope = Wardrik.as(wardrik.name, principal, actor: {:trigger, reference})
      event = Wardrik.Workflow.Triggers.read_event(trigger, workflow.triggers, body)
      Engine.start(scope, entry.workflow, owner: owner, event: event, trigger: trigger)
    end
  end

  @doc """
  Sets up the triggers of every workflow, and removes those of workflows that are gone.
  """
  @spec sync_triggers(Wardrik.t()) :: :ok
  def sync_triggers(wardrik) do
    declared =
      wardrik.workflows
      |> Map.keys()
      |> Enum.map(&declare(wardrik, &1))

    kept =
      wardrik
      |> Owned.all(__MODULE__)
      |> Enum.concat(declared)
      |> Enum.map(&Owned.reference(&1.owner, &1.name))

    gone =
      wardrik
      |> Engine.triggers()
      |> Wardrik.Triggers.agents()
      |> Enum.reject(&(&1 in kept))

    Enum.each(kept ++ gone, fn reference ->
      {owner, name} = Owned.parse_reference(reference)
      :ok = sync_triggers(wardrik, owner, name)
    end)
  end

  defp sync_triggers(wardrik, owner, name) do
    triggers =
      case fetch(wardrik, owner, name) do
        {:ok, entry, _source} -> list_triggers(entry)
        {:error, _error} -> []
      end

    wardrik
    |> Engine.triggers()
    |> Wardrik.Triggers.put(Owned.reference(owner, name), triggers, timezone: wardrik.timezone)
  end

  defp list_triggers(entry) do
    {:ok, workflow} = read(entry.workflow)
    workflow.triggers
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

  defp build(owner, name, workflow, saved_by \\ nil),
    do: %{owner: owner, name: name, workflow: workflow, saved_by: saved_by}

  defp show(%{owner: owner, name: name, workflow: workflow, saved_by: saved_by}, source) do
    {:ok, decoded} = Workflow.decode(workflow)

    %{
      "owner" => owner,
      "name" => name,
      "source" => source,
      "saved_by" => saved_by,
      "workflow" => workflow,
      "jobs" => Enum.map(decoded.jobs, &WorkflowRuns.show_plan/1)
    }
  end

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
