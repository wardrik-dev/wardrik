defmodule Wardrik.Operations.Policies do
  @moduledoc false

  # The policies that owners save for their agents. The deployment's policies come from Wardrik's
  # `:policies` option, and no owner can save a policy with one of their names, so each name
  # refers to one policy. The resolver gives each agent the saved policies it may use. Using
  # another owner's policy is `policy.use`.

  @behaviour Wardrik.Owned
  @behaviour Wardrik.Format

  alias Wardrik.Authorizer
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

  @doc """
  Lists the owner's policies. The deployment's include those Wardrik's `:policies` names. Each
  policy lists the agents that use it, of those the scope may see.
  """
  @spec list(Scope.t(), map()) :: {:ok, map()}
  def list(%Scope{wardrik: wardrik} = scope, %{"owner" => owner}) do
    named = list_named(wardrik)
    declared = if owner == Owned.deployment(), do: declare(scope, named), else: []
    owned = Owned.own(wardrik, __MODULE__, owner)
    {:ok, %{"policies" => declared ++ Enum.map(owned, &describe(scope, &1, named))}}
  end

  @doc """
  Checks whether the owner can save the policy `"policy"` as `"name"`, without saving it.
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
  Creates the owner's policy `"name"`, or replaces it. Running agents that use the policy apply
  the new version from their next turn.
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
      named = list_named(wardrik)
      _failed = Resolution.refresh(wardrik, Map.get(named, name, []))
      {:ok, describe(scope, policy, named)}
    end
  end

  @doc "Removes one of the owner's policies, unless an agent uses it. Returns the policy as it was."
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
      {:ok, describe(scope, policy, list_named(wardrik))}
    end
  end

  @doc """
  Returns the saved policies that `principal`'s agents may use, by name, in the shape that
  `Wardrik.Resolved`'s `:policies` takes. For each name, it picks the principal's own policy,
  else a policy that another owner lets the principal use. A name that more than one other owner
  offers is left out.
  """
  @spec list_reached(Wardrik.t(), Principal.t()) :: %{String.t() => Wardrik.Policy.t()}
  def list_reached(wardrik, principal) do
    kept = Owned.all(wardrik, __MODULE__)

    for {name, named} <- Enum.group_by(kept, & &1.name),
        %{fields: fields} <- [Owned.choose(wardrik, principal, named, @use)],
        {:ok, policy} <- [Wardrik.Policy.decode(fields, name: name, timezone: wardrik.timezone)],
        into: %{},
        do: {name, policy}
  end

  defp describe(%Scope{wardrik: wardrik} = scope, %{name: name} = policy, named) do
    users = list_users(wardrik, policy, Map.get(named, name, []))

    %{
      "owner" => policy.owner,
      "name" => name,
      "source" => "runtime",
      "policy" => policy.fields,
      "agents" => show_visible(users, scope)
    }
  end

  defp declare(%Scope{wardrik: wardrik} = scope, named) do
    declared = Map.take(named, Map.keys(wardrik.policies))

    ids =
      declared
      |> Map.values()
      |> Enum.concat()
      |> Enum.uniq()

    names = Resolution.read_display_names(wardrik, Definitions.fetch_many(wardrik, ids))

    for {name, policy} <- Enum.sort(wardrik.policies) do
      users = for id <- Map.get(named, name, []), do: {id, Map.get(names, id, id)}

      %{
        "owner" => Owned.deployment(),
        "name" => name,
        "source" => "config",
        "policy" => Wardrik.Policy.to_json(policy),
        "agents" => show_visible(users, scope)
      }
    end
  end

  defp show_visible(users, scope) do
    resources = for {id, _name} <- users, do: {:agent, id}
    allowed = Authorizer.filter_allowed(scope, resources, "agent.read")

    for {id, name} <- users,
        {:agent, id} in allowed,
        do: %{"id" => id, "name" => name}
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
           "#{name} comes from the deployment's configuration, such as a file in policies/, " <>
             "and can be changed only there. To save your version, use a new name, such as " <>
             "#{name}-2, and set policy: #{name}-2 in the agent's definition."
         )},
      else: :ok
  end

  defp not_removed(wardrik, owner, name) do
    if Map.has_key?(wardrik.policies, name),
      do:
        {:error,
         Error.new(
           :invalid_request,
           "#{name} comes from the deployment's configuration. To remove it, delete its file " <>
             "and reload."
         )},
      else: {:error, Error.new(:not_found, "#{owner} has no policy #{name}.")}
  end

  defp check_unheld(wardrik, %{name: name} = policy) do
    ids =
      wardrik
      |> list_named()
      |> Map.get(name, [])

    held = for {_id, agent} <- list_users(wardrik, policy, ids), do: agent

    case held do
      [] -> :ok
      held -> {:error, Error.new(:conflict, say_held(held, name))}
    end
  end

  defp say_held([agent], name),
    do:
      "#{agent} uses #{name}. Change #{agent}'s definition to name another policy, then remove " <>
        "#{name}."

  defp say_held(agents, name) do
    named = Enum.join(agents, ", ")
    "#{named} use #{name}. Change their definitions to name another policy, then remove #{name}."
  end

  defp list_users(_wardrik, _policy, []), do: []

  defp list_users(wardrik, %{name: name} = policy, ids) do
    offered = for %{name: ^name} = offer <- Owned.all(wardrik, __MODULE__), do: offer

    for id <- ids,
        {:ok, resolved} <- [Resolver.resolve_current(wardrik, id)],
        reaches?(wardrik, resolved, {policy, offered}),
        do: {id, Map.get(resolved.defaults, "display_name", id)}
  end

  defp reaches?(_wardrik, %{principal: nil}, _policy), do: false

  defp reaches?(wardrik, %{principal: principal}, {%{owner: owner}, offered}),
    do: match?(%{owner: ^owner}, Owned.choose(wardrik, principal, offered, @use))

  defp list_named(wardrik) do
    boundaries = Definitions.boundaries(wardrik)

    pairs =
      for {id, definition} <- Definitions.all(wardrik),
          name <- Enum.uniq([definition["policy"], boundaries[id]]),
          is_binary(name),
          do: {name, id}

    Enum.group_by(pairs, &elem(&1, 0), &elem(&1, 1))
  end

  defp change(scope, type, {owner, name}),
    do:
      Changes.record_deployment(scope,
        type: type,
        subject: "policies/" <> name,
        data: %{"policy" => %{"name" => name}, "owner" => owner}
      )
end
