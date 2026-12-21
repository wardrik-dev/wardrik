defmodule WardrikDaemon.Web.Assistant do
  @moduledoc false

  alias WardrikDaemon.AgentRecords
  alias WardrikDaemon.Owners
  alias WardrikDaemon.Web.Settings

  @doc """
  Returns the ID of the assistant in the org of the person on the page, or `nil`. A person outside
  every org, such as the deployment's admin, gets the deployment's org's.
  """
  @spec find(Wardrik.Scope.t()) :: String.t() | nil
  def find(%{principal: %{id: person}}) do
    %{store: store, config: config} = Settings.daemon()
    org = find_org(person, config.org)

    store
    |> AgentRecords.in_org(org)
    |> Enum.find_value(&if(&1.name == "assistant", do: &1.id))
  end

  defp find_org(person, org) do
    if String.contains?(person, "/"), do: Owners.org(person), else: org
  end
end
