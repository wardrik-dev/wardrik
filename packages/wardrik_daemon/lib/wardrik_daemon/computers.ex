defmodule WardrikDaemon.Computers do
  @moduledoc """
  Gives an agent the computers `config.yaml`'s `computers` names, each as a tool group of the same
  name.

      tools: [app]

    * The agent's org must use the computer. See `WardrikDaemon.Config.Orgs`.
    * Each tool is named `<computer>__<tool>`, as `app__run`.

  See `WardrikDaemon.Config.Computers` and `WardrikComputer`.
  """

  @behaviour Wardrik.Capability

  alias WardrikDaemon.Config
  alias WardrikDaemon.Config.Orgs
  alias WardrikDaemon.Owners

  @doc "Returns the process that runs the computers, or none if `config.yaml` names none."
  @spec children(atom(), Config.t()) :: [Supervisor.child_spec() | {module(), keyword()}]
  def children(_wardrik, %Config{computers: %{templates: []}}), do: []

  def children(wardrik, %Config{computers: computers}) do
    [
      {WardrikComputer,
       name: name(wardrik),
       adapter: computers.adapter,
       templates: computers.templates,
       storage: computers.storage}
    ]
  end

  @doc "Returns each computer by name, as Wardrik's `:capabilities` option takes them."
  @spec capabilities(atom(), Wardrik.Store.t(), Config.t()) :: [{String.t(), {module(), map()}}]
  def capabilities(wardrik, store, config) do
    for {name, _template} <- config.computers.templates,
        do:
          {name,
           {__MODULE__, %{computers: name(wardrik), store: store, config: config, name: name}}}
  end

  @impl Wardrik.Capability
  def tools(context, %{computers: computers, store: store, config: config, name: name}) do
    org = Owners.org_of(store, {:agent, context.agent_id})

    if Orgs.serves?(config, kind: :computers, name: name, org: org),
      do: WardrikComputer.tools(context, name: computers, template: name, prefix: name <> "__"),
      else: []
  end

  defp name(wardrik), do: Module.concat(wardrik, Computers)
end
