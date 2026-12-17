defmodule WardrikDaemon.Computers do
  @moduledoc """
  Gives an agent the computers `config.yaml`'s `computers` names, each as a tool group of the same
  name.

      tools: [app]

    * The agent's org must use the computer. See `WardrikDaemon.Config.Orgs`.
    * Each tool is named `<computer>__<tool>`, as `app__run`.

  It also starts the process that runs every computer, including those that owners save. See
  `WardrikDaemon.OwnedComputers`, `WardrikDaemon.Config.Computers` and `WardrikComputer`.
  """

  @behaviour Wardrik.Capability

  alias WardrikDaemon.Config
  alias WardrikDaemon.Config.Orgs
  alias WardrikDaemon.DeploymentKeys
  alias WardrikDaemon.Owners

  @doc """
  Returns the child spec of the process that runs the computers. Without `sprites.token` in
  `config.yaml`, it reads the deployment's secret `SPRITES_TOKEN` for each request, so a token saved
  while the daemon runs works at once. It reads the keys of `media` the same way. See
  `WardrikDaemon.Config.Media`.

  ## Options

    * `:vault` - required. The deployment's secrets, as `t:WardrikDaemon.Config.vault/0`.
  """
  @spec child(atom(), Config.t(), vault: Config.vault()) :: {module(), keyword()}
  def child(wardrik, %Config{computers: computers}, opts) do
    {adapter, sprites} = computers.adapter
    keys = {DeploymentKeys, vault: Keyword.fetch!(opts, :vault)}

    {WardrikComputer,
     name: name(wardrik),
     adapter: {adapter, Keyword.put(sprites, :keys, keys)},
     templates: computers.templates,
     storage: put_keys(computers.storage, keys)}
  end

  defp put_keys(nil, _keys), do: nil
  defp put_keys({storage, opts}, keys), do: {storage, Keyword.put(opts, :keys, keys)}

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

  @doc "Returns the name of the process that runs `wardrik`'s computers."
  @spec name(atom()) :: atom()
  def name(wardrik), do: Module.concat(wardrik, Computers)
end
