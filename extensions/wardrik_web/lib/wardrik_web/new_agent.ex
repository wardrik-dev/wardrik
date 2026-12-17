defmodule WardrikWeb.NewAgent do
  @moduledoc false

  # Creates the agents that the New agent page and "Save as new agent" define.
  #
  # A daemon gives each agent an ID and keeps its name and owner. Its dashboard creates agents through
  # the WardrikWeb.Deployment. On other dashboards, the agent's ID is what the person types.

  use Phoenix.Component

  alias WardrikWeb.Dashboard
  alias WardrikWeb.Deployment

  @doc "Returns the owners that the new agent can have, or `[]` if agents have no owner here."
  @spec list_owners(Dashboard.t(), Wardrik.Scope.t()) :: [String.t()]
  def list_owners(%Dashboard{deployment: {module, opts}}, scope) do
    if Code.ensure_loaded?(module) and function_exported?(module, :owners, 2),
      do: module.owners(scope, opts),
      else: []
  end

  def list_owners(%Dashboard{}, _scope), do: []

  @doc """
  Creates the agent that the submitted `params` name, with `definition`, and returns its ID.
  """
  @spec create(Dashboard.t(), Wardrik.Scope.t(), map(), map()) ::
          {:ok, String.t()} | {:error, Wardrik.Error.t() | String.t()}
  def create(dashboard, scope, params, definition) do
    owner = params["owner"]

    case String.trim(params["agent_id"] || "") do
      "" when is_nil(owner) -> {:error, "Enter an agent ID."}
      "" -> {:error, "Enter a name for the agent."}
      id when is_nil(owner) -> define(scope, id, definition)
      name -> create_owned(dashboard, scope, {owner, name}, definition)
    end
  end

  defp define(scope, id, definition) do
    with {:ok, _answer} <-
           Wardrik.Scope.run(scope, "agent.define", Map.put(definition, "agent", id)),
         do: {:ok, id}
  end

  defp create_owned(dashboard, scope, {owner, name}, definition) do
    input = Map.merge(definition, %{"owner" => owner, "name" => name})

    with {:ok, %{"id" => id}} <- Deployment.run(dashboard, scope, "agents.create", input),
         do: {:ok, id}
  end

  @doc "Renders the fields that name the agent. `params` fills them."
  attr :owners, :list, required: true
  attr :params, :map, required: true

  @spec fields(map()) :: Phoenix.LiveView.Rendered.t()
  def fields(assigns) do
    ~H"""
    <div class="field">
      <label for="f-id">
        <code>{if @owners == [], do: "id", else: "name"}</code><span class="req">required</span>
      </label>
      <input id="f-id" type="text" name="agent_id" value={@params["agent_id"]} autocomplete="off" />
      <div :if={@owners == []} class="hint">The new agent's ID.</div>
      <div :if={@owners != []} class="hint">
        The new agent's name. Two agents in the same organization can't have the same name.
      </div>
    </div>
    <input :if={match?([_only], @owners)} type="hidden" name="owner" value={hd(@owners)} />
    <div :if={match?([_first, _second | _rest], @owners)} class="field">
      <label for="f-owner"><code>owner</code><span class="req">required</span></label>
      <select id="f-owner" name="owner">
        <option :for={owner <- @owners} value={owner} selected={owner == @params["owner"]}>
          {owner}
        </option>
      </select>
      <div class="hint">The organization or person that the agent belongs to.</div>
    </div>
    """
  end
end
