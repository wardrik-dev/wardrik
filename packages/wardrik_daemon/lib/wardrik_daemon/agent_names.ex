defmodule WardrikDaemon.AgentNames do
  @moduledoc """
  Finds the agents that workflow steps name, in the org of the workflow run's owner. The
  deployment's runs name the agents of the daemon's own org. A step may also name an agent of
  that org by its ID.
  """

  @behaviour Wardrik.AgentDirectory

  alias Wardrik.AgentDirectory.Request
  alias WardrikDaemon.AgentRecords
  alias WardrikDaemon.Owners

  @impl true
  def find(%Request{owner: owner, name: name}, %{store: store} = config) do
    org = find_org(config, owner)

    case AgentRecords.fetch_by_name(store, org, name) do
      {:ok, record} -> {:ok, record.id}
      :error -> find_id(store, org, name)
    end
  end

  defp find_org(%{org: org}, "deployment"), do: org
  defp find_org(_config, owner), do: Owners.org(owner)

  defp find_id(store, org, id) do
    case AgentRecords.fetch(store, id) do
      {:ok, %{org: ^org}} -> {:ok, id}
      _other -> :error
    end
  end
end
