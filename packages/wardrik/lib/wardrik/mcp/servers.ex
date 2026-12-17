defmodule Wardrik.MCP.Servers do
  @moduledoc false

  use GenServer

  alias Wardrik.MCP.Connection
  alias Wardrik.MCP.Server
  alias Wardrik.MCP.Tool

  @doc "Starts the server registry and the servers in `settings`."
  @spec start_link(map()) :: GenServer.on_start()
  def start_link(settings),
    do: GenServer.start_link(__MODULE__, settings, name: name(settings.mcp))

  @doc """
  Adds the server `name`, or replaces the one with that name and closes its connections. With a
  store, every node reaches it.
  """
  @spec put(atom(), String.t(), keyword()) :: :ok | {:error, String.t()}
  def put(mcp, name, opts) do
    mcp
    |> name()
    |> GenServer.call({:put, name, opts})
  end

  @doc "Removes the server `name`. Only servers added at runtime can be removed."
  @spec remove(atom(), String.t()) :: :ok | {:error, :not_found | String.t()}
  def remove(mcp, name) do
    mcp
    |> name()
    |> GenServer.call({:remove, name})
  end

  @doc "Returns every server, by name. Raises `ArgumentError` if `mcp` isn't started."
  @spec all(atom()) :: %{String.t() => Server.t()}
  def all(mcp) do
    mcp
    |> table()
    |> :ets.match({{:server, :"$1"}, :"$2"})
    |> Map.new(fn [name, server] -> {name, server} end)
  end

  @doc "Returns the tools of the server `name`."
  @spec tools(atom(), String.t()) :: [Wardrik.Tool.t()]
  def tools(mcp, name), do: offer(mcp, read(mcp, {:server, name}))

  @doc """
  Returns the tools of the server `name`. If nobody has connected to it yet, it connects as the
  principal the turn acts for, who may have to sign in first.
  """
  @spec fetch_tools(atom(), String.t(), Wardrik.Context.t()) ::
          {:ok, [Wardrik.Tool.t()]}
          | {:park, Wardrik.Credentials.Authorization.t()}
          | {:error, term()}
  def fetch_tools(mcp, name, context) do
    server = read(mcp, {:server, name})

    with :ok <- ensure_listed(mcp, server, context), do: {:ok, tools(mcp, name)}
  end

  @doc "Stores the tools listed by a server reached with a credential."
  @spec store_listed_tools(atom(), String.t(), [map()]) :: :ok
  def store_listed_tools(mcp, name, definitions) do
    mcp
    |> name()
    |> GenServer.call({:listed, name, definitions})
  end

  @doc "Reconnects each server of `:owner` whose headers name the `:secret`."
  @spec reconnect(atom(), owner: String.t() | nil, secret: String.t()) :: :ok
  def reconnect(mcp, args) do
    owner = Keyword.fetch!(args, :owner)
    secret = Keyword.fetch!(args, :secret)

    mcp
    |> name()
    |> GenServer.call({:reconnect, owner, secret})
  end

  @doc "Re-reads the servers in the store now."
  @spec reconcile(atom()) :: :ok
  def reconcile(mcp) do
    mcp
    |> name()
    |> GenServer.call(:reconcile)
  end

  @impl GenServer
  def init(settings) do
    table = name(settings.mcp)
    :ets.new(table, [:named_table, :protected, read_concurrency: true])
    true = :ets.insert(table, {:store, settings.store})
    static = MapSet.new(settings.servers, fn {name, _opts} -> to_string(name) end)
    {:ok, %{settings: settings, static: static, servers: %{}}, {:continue, :start}}
  end

  @impl GenServer
  def handle_continue(:start, %{settings: settings} = state) do
    state =
      Enum.reduce(settings.servers, state, fn {name, opts}, state ->
        start(state, Server.new!(name, opts))
      end)

    tick(settings)
    {:noreply, handle_reconcile(state)}
  end

  @impl GenServer
  def handle_call({:put, name, opts}, _from, state) do
    with :ok <- check_added(state, name),
         {:ok, server} <- build(state.settings, name, opts),
         :ok <- Server.reachable(server),
         :ok <- forget(state.settings, name),
         :ok <- keep(state.settings, name, opts) do
      state = stop(state, name)
      {:reply, :ok, start(state, server)}
    else
      {:error, why} -> {:reply, {:error, why}, state}
    end
  end

  def handle_call({:remove, name}, _from, state) do
    cond do
      MapSet.member?(state.static, name) ->
        {:reply, {:error, "#{name} is a server the app starts with"}, state}

      Map.has_key?(state.servers, name) ->
        forget(state.settings, name)
        {:reply, :ok, stop(state, name)}

      true ->
        {:reply, {:error, :not_found}, state}
    end
  end

  def handle_call(:reconcile, _from, state), do: {:reply, :ok, handle_reconcile(state)}

  def handle_call({:reconnect, owner, secret}, _from, %{settings: settings} = state) do
    for {name, %Server{owner: ^owner} = server} <- state.servers, Server.names?(server, secret) do
      :ok = Connection.close(settings.mcp, name)
      if server.credential_name == nil, do: connect(settings.mcp, server)
    end

    {:reply, :ok, state}
  end

  def handle_call({:listed, name, definitions}, _from, %{settings: settings} = state) do
    if settings.store,
      do:
        {:ok, _vsn} =
          settings.store
          |> tools()
          |> Wardrik.Store.put(name, definitions)

    table = name(settings.mcp)
    true = :ets.insert(table, {{:listed, name}, definitions})
    {:reply, :ok, state}
  end

  @impl GenServer
  def handle_info(:reconcile, state) do
    tick(state.settings)
    {:noreply, handle_reconcile(state)}
  end

  defp offer(_mcp, nil), do: []

  defp offer(mcp, %Server{credential_name: nil} = server),
    do: Connection.tools(mcp, server.name)

  defp offer(mcp, server) do
    case store_listed_tools(mcp, server.name) do
      nil -> [Tool.connect(server)]
      definitions -> Tool.build_offered(server, definitions)
    end
  end

  defp ensure_listed(_mcp, nil, _context), do: :ok
  defp ensure_listed(_mcp, %Server{credential_name: nil}, _context), do: :ok

  defp ensure_listed(mcp, server, context) do
    case store_listed_tools(mcp, server.name) do
      nil -> list_as(server, context)
      _definitions -> :ok
    end
  end

  defp list_as(server, context) do
    with {:ok, _client} <- Connection.open(server, context), do: :ok
  end

  defp store_listed_tools(mcp, name) do
    case {read(mcp, {:listed, name}), read(mcp, :store)} do
      {nil, nil} -> nil
      {nil, store} -> store_tools(store, name)
      {definitions, _store} -> definitions
    end
  end

  defp read(mcp, key) do
    table = table(mcp)

    case :ets.lookup(table, key) do
      [{^key, value}] -> value
      [] -> nil
    end
  end

  defp table(mcp) do
    name = name(mcp)
    if :ets.whereis(name) == :undefined, do: raise(ArgumentError, not_started(mcp))
    name
  end

  defp not_started(mcp) do
    "#{inspect(mcp)} isn't started. Add {Wardrik.MCP, name: #{inspect(mcp)}, servers: servers} to your supervision tree, ahead of what uses it."
  end

  defp build(settings, name, opts) do
    values = Keyword.values(opts)

    if Enum.any?(values, &is_function/1),
      do: {:error, "a server added as the app runs takes its options as data"},
      else: {:ok, build_server(settings, name, opts)}
  rescue
    error in NimbleOptions.ValidationError -> {:error, Exception.message(error)}
  end

  defp build_server(settings, name, opts), do: %{Server.new!(name, opts) | check: settings.check}

  defp check_added(state, name) do
    if MapSet.member?(state.static, name),
      do: {:error, "#{name} is a server the app starts with"},
      else: :ok
  end

  defp keep(%{store: nil}, _name, _opts), do: :ok

  defp keep(%{store: store}, name, opts) do
    servers = servers(store)
    with {:ok, _vsn} <- Wardrik.Store.put(servers, name, opts), do: :ok
  end

  defp forget(%{store: nil}, _name), do: :ok

  defp forget(%{store: store}, name) do
    servers = servers(store)
    tools = tools(store)
    with :ok <- Wardrik.Store.delete(servers, name), do: Wardrik.Store.delete(tools, name)
  end

  defp start(%{settings: settings} = state, server) do
    server = %{server | mcp: settings.mcp, secret: settings.secret}

    if server.credential_name == nil, do: connect(settings.mcp, server)
    table = name(settings.mcp)
    true = :ets.insert(table, {{:server, server.name}, server})
    %{state | servers: Map.put(state.servers, server.name, server)}
  end

  defp connect(mcp, server) do
    supervisor = Connection.supervisor(mcp)

    case DynamicSupervisor.start_child(supervisor, {Connection, {server, nil, nil}}) do
      {:ok, _pid} -> :ok
      {:error, {:already_started, _pid}} -> :ok
    end
  end

  defp stop(state, name) do
    :ok = Connection.close(state.settings.mcp, name)
    table = name(state.settings.mcp)
    true = :ets.delete(table, {:server, name})
    true = :ets.delete(table, {:listed, name})
    %{state | servers: Map.delete(state.servers, name)}
  end

  defp handle_reconcile(%{settings: %{store: nil}} = state), do: state

  defp handle_reconcile(%{settings: settings} = state) do
    stored = servers(settings.store)

    kept =
      stored
      |> Wardrik.Store.keys()
      |> MapSet.new()

    state =
      Enum.reduce(kept, state, fn name, state ->
        if Map.has_key?(state.servers, name),
          do: state,
          else: start(state, build_server(settings, name, Wardrik.Store.get(stored, name)))
      end)

    gone =
      for {name, _server} <- state.servers,
          not MapSet.member?(state.static, name),
          not MapSet.member?(kept, name),
          do: name

    Enum.reduce(gone, state, &stop(&2, &1))
  end

  defp tick(%{reconcile: :infinity}), do: :ok
  defp tick(%{reconcile: ms}), do: Process.send_after(self(), :reconcile, ms)

  defp name(mcp), do: Module.concat(mcp, "Servers")

  defp servers(store), do: Wardrik.Store.scope(store, "servers", format: Server)
  defp tools(store), do: Wardrik.Store.scope(store, "tools")

  defp store_tools(store, name) do
    tools = tools(store)
    Wardrik.Store.get(tools, name)
  end
end
