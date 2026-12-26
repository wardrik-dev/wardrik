defmodule WardrikDaemon.Web.Resolver do
  @moduledoc false
  @behaviour WardrikWeb.Resolver

  alias Wardrik.Error
  alias WardrikDaemon.AgentRecords
  alias WardrikDaemon.Authenticator
  alias WardrikDaemon.Health
  alias WardrikDaemon.ModelCatalog
  alias WardrikWeb.Resolver.Request

  @impl true
  def scope(%Request{session: %{"wardrik_token" => secret}, endpoint: endpoint}, _opts) do
    %{store: store, wardrik: wardrik} = daemon = endpoint.config(:daemon)

    case Authenticator.for_secret(store, wardrik, secret) do
      {:ok, scope} ->
        :ok = WardrikDaemon.Web.renew(daemon, secret)
        {:ok, scope}

      :error ->
        sign_out()
    end
  end

  def scope(_request, _opts), do: sign_out()

  @impl true
  def names(%Request{endpoint: endpoint}, ids, _opts) do
    %{store: store, wardrik: wardrik} = endpoint.config(:daemon)

    records =
      store
      |> AgentRecords.fetch_many(ids)
      |> Map.values()

    WardrikDaemon.Agents.read_display_names(wardrik, records)
  end

  @impl true
  def models(%Request{endpoint: endpoint} = request, opts) do
    %{wardrik: wardrik, health: health} = endpoint.config(:daemon)
    running = Wardrik.Instance.fetch!(wardrik)

    endpoints =
      running.endpoints
      |> Map.keys()
      |> Enum.map(&{&1, &1})

    with {:ok, scope} <- scope(request, opts),
         {:ok, held} <- Health.list_held(health, scope) do
      endpoints ++ ModelCatalog.list_choices(held)
    else
      {:error, _hidden} -> endpoints
    end
  end

  @impl true
  def timezone(%Request{endpoint: endpoint}, _opts) do
    %{wardrik: wardrik} = endpoint.config(:daemon)
    Wardrik.Instance.fetch!(wardrik).timezone
  end

  defp sign_out, do: {:error, Error.new(:unauthorized, "Sign in with wardrik web.")}
end
