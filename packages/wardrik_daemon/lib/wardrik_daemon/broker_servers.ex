defmodule WardrikDaemon.BrokerServers do
  @moduledoc """
  Keeps the deployment's MCP servers that the credential broker lists. It runs when `config.yaml`
  sets `broker`.

  It asks the broker for its servers when the daemon starts, and again after the `expires_in`
  that the broker answers, which is 300 seconds unless set. See
  `Wardrik.Credentials.Broker.list_servers/1`.

    * Each server the broker lists is saved as one of the deployment's servers, signed in with
      the credential the broker gives. It is saved as the deployment's admin, so the audit names
      the admin.
    * A server that is saved again keeps the `gated` and `except` names it has, which a pack may
      have added when it was installed.
    * A deployment server that signs in with a credential the broker answers, and that the broker
      no longer lists, is removed.
    * A server name that `config.yaml` declares, or that the deployment saved with another sign-in,
      is left as it is, and the daemon logs why.
    * When the broker answers an error, or lists no servers, nothing changes. A broker that doesn't
      list servers can answer `{"error": "..."}`.
  """

  use GenServer

  alias Wardrik.Credentials.Broker
  alias Wardrik.Credentials.Broker.Server
  alias WardrikDaemon.Agents

  require Logger

  @kept ~w(gated except)
  @retry_seconds 300
  @starting_seconds 5

  @doc "Starts it for the Wardrik named `:wardrik`."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    instance = Keyword.fetch!(opts, :wardrik)
    GenServer.start_link(__MODULE__, instance, name: build_name(instance))
  end

  @doc "Returns the name of the process that keeps the broker's servers for the Wardrik `instance`."
  @spec build_name(atom()) :: atom()
  def build_name(instance), do: Module.concat(instance, BrokerServers)

  @impl GenServer
  def init(instance), do: {:ok, instance, {:continue, :list}}

  @impl GenServer
  def handle_continue(:list, instance) do
    seconds = sync_servers(instance)
    Process.send_after(self(), :list, seconds * 1000)
    {:noreply, instance}
  end

  @impl GenServer
  def handle_info(:list, instance), do: {:noreply, instance, {:continue, :list}}

  @impl GenServer
  def handle_call(:sync, _from, instance) do
    seconds = sync_servers(instance)
    {:reply, seconds, instance}
  end

  @doc """
  Asks the broker of the Wardrik named `instance` for its servers now, and saves and removes
  servers to match, in turn with the regular asks. Returns the seconds until the next regular
  ask would follow.
  """
  @spec sync(atom()) :: pos_integer()
  def sync(instance) do
    instance
    |> build_name()
    |> GenServer.call(:sync, 60_000)
  end

  defp sync_servers(instance) do
    case Wardrik.Instance.fetch(instance) do
      {:ok, wardrik} -> ask_broker(wardrik)
      :error -> @starting_seconds
    end
  end

  defp ask_broker(wardrik) do
    case Broker.list_servers(wardrik) do
      {:ok, %{servers: listed, expires_in: seconds}} ->
        apply_listed(wardrik, listed)
        seconds

      {:error, why} ->
        Logger.debug("The credential broker listed no servers: #{why}")
        @retry_seconds
    end
  end

  defp apply_listed(wardrik, listed) do
    scope = Agents.scope(wardrik: wardrik.name)

    case Wardrik.run(scope, "servers.list", %{"owner" => "deployment"}) do
      {:ok, %{"servers" => saved}} ->
        apply_to_saved(scope, wardrik, saved, listed)

      {:error, error} ->
        Logger.warning("The deployment's MCP servers don't read: #{error.message}")
    end
  end

  defp apply_to_saved(scope, wardrik, saved, listed) do
    held = Map.new(saved, &{&1["name"], &1})

    Enum.each(listed, &put_listed(scope, wardrik, held, &1))

    names = MapSet.new(listed, & &1.name)

    held
    |> Map.values()
    |> Enum.filter(&broker_server?(wardrik, &1))
    |> Enum.reject(&MapSet.member?(names, &1["name"]))
    |> Enum.each(&remove_unlisted(scope, &1))
  end

  defp put_listed(scope, wardrik, held, %Server{name: name} = server) do
    case Map.fetch(held, name) do
      :error -> save_server(scope, server, %{})
      {:ok, saved} -> update_server(scope, wardrik, server, saved)
    end
  end

  defp update_server(scope, wardrik, server, saved) do
    cond do
      not broker_server?(wardrik, saved) ->
        Logger.warning(
          "The credential broker lists the MCP server #{server.name}, but the deployment has one by that name already. It keeps its own."
        )

      same_server?(server, saved) ->
        :ok

      true ->
        kept = Map.take(saved["settings"], @kept)
        save_server(scope, server, kept)
    end
  end

  defp save_server(scope, %Server{} = server, kept) do
    input =
      Map.merge(kept, %{
        "owner" => "deployment",
        "name" => server.name,
        "url" => server.url,
        "auth" => %{"broker" => %{"credential" => server.credential}},
        "trusted" => server.trusted
      })

    case Wardrik.run(scope, "servers.put", input) do
      {:ok, _answer} ->
        :ok

      {:error, error} ->
        Logger.warning(
          "The MCP server #{server.name} that the credential broker lists wasn't saved: #{error.message}"
        )
    end
  end

  defp remove_unlisted(scope, %{"name" => name}) do
    case Wardrik.run(scope, "servers.remove", %{"owner" => "deployment", "name" => name}) do
      {:ok, _removed} ->
        :ok

      {:error, error} ->
        Logger.warning(
          "The MCP server #{name}, which the credential broker no longer lists, wasn't removed: #{error.message}"
        )
    end
  end

  defp broker_server?(wardrik, %{
         "source" => "runtime",
         "settings" => %{"auth" => %{"broker" => %{"credential" => credential}}}
       }),
       do: Broker.answers?(wardrik, credential)

  defp broker_server?(_wardrik, _saved), do: false

  defp same_server?(%Server{} = server, %{"settings" => settings} = saved) do
    saved["url"] == server.url and
      settings["auth"] == %{"broker" => %{"credential" => server.credential}} and
      Map.get(settings, "trusted", false) == server.trusted
  end
end
