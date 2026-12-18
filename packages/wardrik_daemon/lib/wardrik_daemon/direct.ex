defmodule WardrikDaemon.Direct do
  @moduledoc """
  Answers a channel's direct messages with the agent its `direct` names in `config.yaml`. It's the
  daemon's `Wardrik.Chat.Agents`. Every other room uses the agent it was bound to.

      channels:
        slack: {type: slack, ..., direct: assistant}

  The agent is the one of that name in the org the channel serves, or the deployment's org for a
  channel every org shares.
  """

  @behaviour Wardrik.Chat.Agents

  alias WardrikDaemon.AgentRecords

  @impl Wardrik.Chat.Agents
  def find_agent(%Wardrik.Chat.Agents.Request{direct?: true}, opts), do: fetch_agent(opts)
  def find_agent(%Wardrik.Chat.Agents.Request{}, _opts), do: :default

  @doc "Returns the ID of the agent `opts` name, in the org they give."
  @spec fetch_agent(keyword()) :: {:ok, String.t()} | {:error, String.t()}
  def fetch_agent(opts) do
    name = Keyword.fetch!(opts, :name)
    store = Keyword.fetch!(opts, :store)
    org = Keyword.fetch!(opts, :org)

    case AgentRecords.fetch_by_name(store, org, name) do
      {:ok, %{id: id}} -> {:ok, id}
      :error -> {:error, "There's no agent #{name} to answer direct messages."}
    end
  end

  @doc """
  Adds the daemon and an org to each channel's `agents` option, so it finds its agent in that org. `org` is the
  deployment's.
  """
  @spec place(
          [{atom() | String.t(), {module(), keyword()}}],
          WardrikDaemon.CreateAgent.daemon(),
          String.t()
        ) :: [{atom() | String.t(), {module(), keyword()}}]
  def place(channels, daemon, org) do
    for {name, {adapter, opts}} <- channels do
      {name,
       {adapter,
        Keyword.replace_lazy(opts, :agents, &locate(&1, daemon, resolve_owner(opts, org)))}}
    end
  end

  defp locate({module, opts}, daemon, org) when module in [__MODULE__, __MODULE__.Members],
    do: {module, opts ++ [store: daemon.store, wardrik: daemon.wardrik, org: org]}

  defp locate(direct, _daemon, _org), do: direct

  defp resolve_owner(opts, org) do
    case Keyword.fetch!(opts, :owner) do
      "*" -> org
      owner -> owner
    end
  end
end
