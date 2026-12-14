defmodule Wardrik.Operations.Policies do
  @moduledoc false

  # The policies owners keep, which their agents' definitions name. The deployment's are those
  # Wardrik's `:policies` names; their names are taken for every owner, so a name always means
  # one policy. Your resolver gives each agent the policies it reaches; reaching another owner's
  # is `policy.use`.

  @behaviour Wardrik.Owned
  @behaviour Wardrik.Format

  alias Wardrik.Definitions
  alias Wardrik.Error
  alias Wardrik.Operations.Changes
  alias Wardrik.Owned
  alias Wardrik.Principal
  alias Wardrik.Resolution
  alias Wardrik.Resolver
  alias Wardrik.Scope

  @use {"policy.use", :policy}

  @impl Wardrik.Owned
  def kind, do: "policies"

  @impl Wardrik.Format
  def version, do: 1

  @impl Wardrik.Format
  def dump(%{owner: owner, name: name, fields: fields}),
    do: %{"owner" => owner, "name" => name, "fields" => fields}

  @impl Wardrik.Format
  def load(1, %{"owner" => owner, "name" => name, "fields" => fields}),
    do: {:ok, %{owner: owner, name: name, fields: fields}}

  @doc "Lists the owner's policies. The deployment's include those Wardrik's `:policies` names."
  @spec list(Scope.t(), map()) :: {:ok, map()}
  def list(%Scope{wardrik: wardrik}, %{"owner" => owner}) do
    declared = if owner == Owned.deployment(), do: declare(wardrik), else: []
    owned = Owned.own(wardrik, __MODULE__, owner)
    {:ok, %{"policies" => declared ++ Enum.map(owned, &handle_list/1)}}
  end

  @doc """
  Checks whether the policy `"policy"` reads, and whether the owner may save it as `"name"`.
  Saves nothing.
  """
  @spec check(Scope.t(), map()) :: {:ok, map()}
  def check(%Scope{wardrik: wardrik}, %{"name" => name, "policy" => fields}) do
    with :ok <- check_undeclared(wardrik, name),
         {:ok, _policy} <- decode(fields, name) do
      {:ok, %{"valid" => true}}
    else
      {:error, %Error{message: message}} -> {:ok, %{"valid" => false, "problem" => message}}
    end
  end

  @doc """
  Saves the owner's policy `"name"`, in place of any it had. Each awake agent whose definition
  names it is held to it from its next turn.
  """
  @spec put(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def put(%Scope{wardrik: wardrik} = scope, %{
        "owner" => owner,
        "name" => name,
        "policy" => fields
      }) do
    with :ok <- check_undeclared(wardrik, name),
         {:ok, _policy} <- decode(fields, name),
         policy = %{owner: owner, name: name, fields: fields},
         :ok <- Owned.put(wardrik, __MODULE__, policy) do
      change(scope, "policy.saved", {owner, name})
      ids = list_naming(wardrik, name)
      _failed = Resolution.refresh(wardrik, ids)
      {:ok, handle_list(policy)}
    end
  end

  @doc "Removes one of the owner's own policies, unless an agent is held to it. Returns it as it was."
  @spec remove(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def remove(%Scope{wardrik: wardrik} = scope, %{"owner" => owner, "name" => name}) do
    case Owned.get(wardrik, __MODULE__, Owned.reference(owner, name)) do
      nil ->
        not_removed(wardrik, owner, name)

      policy ->
        remove_unheld(scope, policy)
    end
  end

  defp remove_unheld(%Scope{wardrik: wardrik} = scope, %{owner: owner, name: name} = policy) do
    with :ok <- check_unheld(wardrik, policy) do
      :ok = Owned.delete(wardrik, __MODULE__, owner, name)
      change(scope, "policy.removed", {owner, name})
      {:ok, handle_list(policy)}
    end
  end

  @doc """
  Returns the policies `principal`'s agents reach, by name, as `Wardrik.Resolved`'s `:policies`
  takes them: its own of each name, else the one another owner lets it use, else the
  deployment's. A name more than one other owner's would do for is left out.
  """
  @spec list_reached(Wardrik.t(), Principal.t()) :: %{String.t() => Wardrik.Policy.t()}
  def list_reached(wardrik, principal) do
    kept = Owned.all(wardrik, __MODULE__)

    for {name, named} <- Enum.group_by(kept, & &1.name),
        %{fields: fields} <- [Owned.choose(wardrik, principal, named, @use)],
        {:ok, policy} <- [Wardrik.Policy.decode(fields, name: name)],
        into: %{},
        do: {name, policy}
  end

  defp handle_list(%{owner: owner, name: name, fields: fields}),
    do: %{"owner" => owner, "name" => name, "source" => "runtime", "policy" => fields}

  defp declare(wardrik) do
    for {name, policy} <- Enum.sort(wardrik.policies) do
      fields = Wardrik.Policy.to_json(policy)
      %{"owner" => Owned.deployment(), "name" => name, "source" => "config", "policy" => fields}
    end
  end

  defp decode(fields, name) do
    case Wardrik.Policy.decode(fields, name: name) do
      {:ok, policy} ->
        {:ok, policy}

      {:error, message} ->
        {:error, Error.new(:invalid_request, "The policy doesn't read: #{message}")}
    end
  end

  defp check_undeclared(wardrik, name) do
    if Map.has_key?(wardrik.policies, name),
      do:
        {:error,
         Error.new(
           :conflict,
           "#{name} is one of the policies Wardrik starts with, so it changes only where it's " <>
             "declared, as in its file. To save this edit, save it under a new name, such as " <>
             "#{name}-2, and name that policy in the agent's definition."
         )},
      else: :ok
  end

  defp not_removed(wardrik, owner, name) do
    if Map.has_key?(wardrik.policies, name),
      do:
        {:error,
         Error.new(
           :invalid_request,
           "#{name} is one of the policies Wardrik starts with. Remove it where it's declared, " <>
             "as by deleting its file, and reload."
         )},
      else: {:error, Error.new(:not_found, "#{owner} has no policy #{name}.")}
  end

  defp check_unheld(wardrik, %{name: name} = policy) do
    held =
      for id <- list_naming(wardrik, name),
          {:ok, resolved} <- [Resolver.resolve_current(wardrik, id)],
          reaches?(wardrik, resolved, policy),
          do: Map.get(resolved.defaults, "display_name", id)

    case held do
      [] -> :ok
      held -> {:error, Error.new(:conflict, say_held(held, name))}
    end
  end

  defp say_held([agent], name),
    do:
      "#{agent} is held to #{name}. Name another policy in its definition first, then remove it."

  defp say_held(agents, name) do
    named = Enum.join(agents, ", ")

    "#{named} are held to #{name}. Name another policy in their definitions first, then remove it."
  end

  defp reaches?(_wardrik, %{principal: nil}, _policy), do: false

  defp reaches?(wardrik, %{principal: principal}, %{name: name, owner: owner}) do
    named = for %{name: ^name} = policy <- Owned.all(wardrik, __MODULE__), do: policy
    match?(%{owner: ^owner}, Owned.choose(wardrik, principal, named, @use))
  end

  defp list_naming(wardrik, name) do
    for id <- Definitions.ids(wardrik),
        {:ok, definition} <- [Definitions.fetch(wardrik, id)],
        name in [definition["policy"], Definitions.boundary(wardrik, id)],
        do: id
  end

  defp change(scope, type, {owner, name}),
    do:
      Changes.record_deployment(scope,
        type: type,
        subject: "policies/" <> name,
        data: %{"policy" => %{"name" => name}, "owner" => owner}
      )
end
