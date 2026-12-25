defmodule Wardrik.MCP.Connection do
  @moduledoc false
  use GenServer

  alias Anubis.MCP.Response
  alias Wardrik.MCP.Server
  alias Wardrik.MCP.Servers
  alias Wardrik.MCP.Tool
  alias Wardrik.ToolCache

  require Logger

  @first_retry :timer.seconds(1)
  @last_retry :timer.minutes(1)
  @ready :timer.seconds(30)
  @idle :timer.minutes(5)

  @spec child_spec({Server.t(), String.t() | nil, String.t() | nil}) :: Supervisor.child_spec()
  def child_spec({server, who, _token} = args),
    do: %{
      id: {__MODULE__, server.name, who},
      start: {__MODULE__, :start_link, [args]},
      restart: if(who, do: :temporary, else: :permanent)
    }

  @spec start_link({Server.t(), String.t() | nil, String.t() | nil}) :: GenServer.on_start()
  def start_link({server, who, token}) do
    name = {:via, Registry, {registry(server.mcp), {:connection, server.name, who}, hash(token)}}
    GenServer.start_link(__MODULE__, {server, who, token}, name: name)
  end

  @spec registry(atom()) :: atom()
  def registry(mcp), do: Module.concat(mcp, "Registry")

  @spec finch(atom()) :: atom()
  def finch(mcp), do: Module.concat(mcp, "Finch")

  @spec supervisor(atom()) :: atom()
  def supervisor(mcp), do: Module.concat(mcp, "Connections")

  @doc "Returns the tools of the server `name` while it's up, else `[]`."
  @spec tools(atom(), String.t()) :: [Wardrik.Tool.t()]
  def tools(mcp, name) do
    registry = registry(mcp)

    case Registry.lookup(registry, {:up, name}) do
      [{_pid, true}] -> ToolCache.get({mcp, name}, [])
      _down -> []
    end
  end

  @spec client(Server.t(), String.t() | nil) :: GenServer.name()
  def client(server, who),
    do: {:via, Registry, {registry(server.mcp), {:client, server.name, who}}}

  @doc """
  Returns the client for the principal the turn acts for.

  Connects with their credential, and reconnects if it changed. If the server refuses the
  credential, it's reported refused and fetched once more.
  """
  @spec open(Server.t(), Wardrik.Context.t()) ::
          {:ok, GenServer.name()}
          | {:park, Wardrik.Credentials.Authorization.t()}
          | {:error, term()}
  def open(server, context), do: open(server, context, :first)

  @doc "Reports the principal's credential refused and closes their connection."
  @spec refuse(Server.t(), Wardrik.Context.t()) :: :ok
  def refuse(server, context) do
    :ok = Wardrik.Credentials.report_refusal(context, server.credential_name)

    registry = registry(server.mcp)
    supervisor = supervisor(server.mcp)

    for {pid, _hash} <- Registry.lookup(registry, {:connection, server.name, who(context)}) do
      DynamicSupervisor.terminate_child(supervisor, pid)
    end

    :ok
  end

  @doc "Returns whether `answer` is the server refusing the credential."
  @spec refused?(term()) :: boolean()
  def refused?({:error, %Anubis.MCP.Error{data: %{original_reason: reason}}}),
    do: authorization_required?(reason)

  def refused?({:error, reason}), do: authorization_required?(reason)
  def refused?(_answer), do: false

  # Anubis.Client 2.2 names the challenge; 2.1 hands back the bare status.
  defp authorization_required?({:authorization_required, _challenge}), do: true
  defp authorization_required?({:http_error, status, _body}) when status in [401, 403], do: true
  defp authorization_required?(_reason), do: false

  defp open(server, context, attempt) do
    case Wardrik.Credentials.fetch(context, server.credential_name) do
      {:ok, token} ->
        server
        |> handle_open(who(context), token)
        |> retry(server, context, attempt)

      {:park, authorization} ->
        {:park, authorization}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp retry({:error, reason} = refusal, server, context, :first) do
    if refused?(refusal) do
      refuse(server, context)
      open(server, context, :again)
    else
      {:error, reason}
    end
  end

  defp retry(opened, _server, _context, _attempt), do: opened

  @doc "Stops every connection to the server `name`."
  @spec close(atom(), String.t()) :: :ok
  def close(mcp, name) do
    registry = registry(mcp)
    supervisor = supervisor(mcp)

    for pid <- Registry.select(registry, [{{{:connection, name, :_}, :"$1", :_}, [], [:"$1"]}]) do
      DynamicSupervisor.terminate_child(supervisor, pid)
    end

    :ok
  end

  @doc "Stops the connections to the server `name` that act for `who`."
  @spec close(atom(), String.t(), String.t()) :: :ok
  def close(mcp, name, who) do
    registry = registry(mcp)
    supervisor = supervisor(mcp)

    for {pid, _hash} <- Registry.lookup(registry, {:connection, name, who}) do
      DynamicSupervisor.terminate_child(supervisor, pid)
    end

    :ok
  end

  # Each client tells every handler, so a connection heeds its own client's notices alone: it
  # runs in the client that told.
  @spec handle_event([atom()], map(), map(), {pid(), GenServer.name()}) :: :ok
  def handle_event(_event, _measurements, %{method: "tools/list_changed"}, {connection, client}) do
    if GenServer.whereis(client) == self(), do: send(connection, :list_changed)
    :ok
  end

  def handle_event(_event, _measurements, _metadata, _connection), do: :ok

  @impl GenServer
  def init({server, who, token}) do
    Process.flag(:trap_exit, true)

    {:ok,
     %{
       server: server,
       who: who,
       token: token,
       client: nil,
       slot: nil,
       retry: @first_retry,
       failure: nil,
       used: 0
     }, {:continue, :connect}}
  end

  @impl GenServer
  def handle_continue(:connect, state) do
    listen_for_changes(state)
    {:noreply, connect(claim(state))}
  end

  @impl GenServer
  def handle_call(:ready, _from, %{failure: nil} = state), do: {:reply, :ok, record_use(state)}

  def handle_call(:ready, _from, %{failure: reason} = state),
    do: {:stop, :normal, {:error, reason}, state}

  @impl GenServer
  def handle_cast(:used, state), do: {:noreply, record_use(state)}

  @impl GenServer
  def handle_info(:connect, state), do: {:noreply, connect(state)}

  def handle_info(:list_changed, %{client: nil} = state), do: {:noreply, state}
  def handle_info(:list_changed, state), do: {:noreply, refresh(state)}

  def handle_info({:idle, used}, %{used: used} = state), do: {:stop, :normal, state}
  def handle_info({:idle, _used}, state), do: {:noreply, state}

  def handle_info({:EXIT, client, _reason}, %{client: client, who: who} = state)
      when is_binary(who),
      do: {:stop, :normal, state}

  def handle_info({:EXIT, client, reason}, %{client: client} = state) do
    put_up(state.server, false)
    tell(state.server, 0)
    {:noreply, retry_later(%{state | client: nil}, reason)}
  end

  def handle_info({:EXIT, _gone, _reason}, state), do: {:noreply, state}

  @impl GenServer
  def terminate(_reason, state) do
    handler = handler(state)
    :telemetry.detach(handler)
    # The client is linked, not supervised: stop it here, so its name is free for the
    # connection that replaces this one.
    disconnect(state)
  end

  defp handle_open(server, who, token) do
    registry = registry(server.mcp)

    with [{pid, hashed}] <- Registry.lookup(registry, {:connection, server.name, who}),
         true <- Process.alive?(pid) do
      reopen(server, who, token, pid, hashed == hash(token))
    else
      _stopped -> start(server, who, token)
    end
  end

  defp reopen(server, who, _token, pid, true) do
    GenServer.cast(pid, :used)
    {:ok, client(server, who)}
  end

  defp reopen(server, who, token, pid, false) do
    supervisor = supervisor(server.mcp)
    DynamicSupervisor.terminate_child(supervisor, pid)
    start(server, who, token)
  end

  defp start(server, who, token) do
    supervisor = supervisor(server.mcp)

    case DynamicSupervisor.start_child(supervisor, {__MODULE__, {server, who, token}}) do
      {:ok, pid} -> ready(server, who, pid)
      {:error, {:already_started, pid}} -> ready(server, who, pid)
      {:error, reason} -> {:error, reason}
    end
  end

  defp ready(server, who, pid) do
    case GenServer.call(pid, :ready, @ready + :timer.seconds(5)) do
      :ok -> {:ok, client(server, who)}
      {:error, reason} -> {:error, reason}
    end
  catch
    :exit, reason -> {:error, reason}
  end

  defp claim(%{server: server} = state) do
    registry = registry(server.mcp)

    if state.who == nil,
      do: {:ok, _owner} = Registry.register(registry, {:up, server.name}, false)

    %{state | slot: slot(registry, 0)}
  end

  defp slot(registry, n) do
    case Registry.register(registry, {:slot, n}, nil) do
      {:ok, _owner} -> n
      {:error, {:already_registered, _pid}} -> slot(registry, n + 1)
    end
  end

  defp connect(state) do
    with {:ok, server, token} <- Server.apply_credential(state.server, state.token),
         :ok <- Server.reachable(server),
         {:ok, server} <- Server.resolve_headers(server),
         {:ok, client} <- start_client(state, server, token) do
      refresh(%{state | client: client})
    else
      {:error, reason} -> fail(state, reason)
    end
  end

  defp refresh(state) do
    case list(state) do
      {:ok, definitions} ->
        %{offer(state, definitions) | retry: @first_retry, failure: nil}

      {:error, reason} ->
        state
        |> disconnect()
        |> fail(reason)
    end
  end

  defp fail(%{who: nil} = state, reason), do: retry_later(state, reason)
  defp fail(state, reason), do: %{state | failure: reason}

  # The server comes with its secrets read, which are never kept in the state.
  defp start_client(%{who: who, slot: slot}, server, token) do
    # This process supervises the client: it traps the exit, and connects again.
    # credo:disable-for-next-line Wardrik.Credo.Check.SupervisedProcesses
    Anubis.Client.start_link(
      name: client(server, who),
      transport_name: {:via, Registry, {registry(server.mcp), {:transport, server.name, who}}},
      transport: Server.transport(server, token),
      client_info: %{
        "name" => "wardrik_mcp #{inspect(server.mcp)} #{slot}",
        "version" => version()
      },
      capabilities: %{}
    )
  end

  defp list(%{server: server, who: who}) do
    client = client(server, who)

    with :ok <- Anubis.Client.await_ready(client, timeout: @ready) do
      page(client, [], [])
    end
  catch
    :exit, {{:error, reason}, {GenServer, :call, _args}} -> {:error, reason}
    :exit, reason -> {:error, reason}
  end

  defp page(client, opts, listed) do
    with {:ok, %Response{result: result}} <- Anubis.Client.list_tools(client, opts) do
      next_page(client, result, listed ++ Map.get(result, "tools", []))
    end
  end

  defp next_page(client, %{"nextCursor" => cursor}, listed) when is_binary(cursor),
    do: page(client, [cursor: cursor], listed)

  defp next_page(_client, _result, listed), do: {:ok, listed}

  defp offer(%{server: server, who: nil} = state, definitions) do
    tools = Tool.build_offered(server, definitions)
    :ok = ToolCache.put({server.mcp, server.name}, tools)
    put_up(server, true)
    tell(server, count_tools(server))
    state
  end

  defp offer(%{server: server} = state, definitions) do
    :ok = Servers.store_listed_tools(server.mcp, server.name, definitions)
    tell(server, count_tools(server))
    state
  end

  defp put_up(server, up?) do
    server.mcp
    |> registry()
    |> Registry.update_value({:up, server.name}, fn _up -> up? end)
  end

  defp count_tools(server) do
    {server.mcp, server.name}
    |> ToolCache.get([])
    |> length()
  end

  defp tell(server, count),
    do:
      :telemetry.execute([:wardrik_mcp, :tools], %{count: count}, %{
        mcp: server.mcp,
        server: server.name
      })

  defp record_use(%{who: nil} = state), do: state

  defp record_use(state) do
    used = state.used + 1
    Process.send_after(self(), {:idle, used}, @idle)
    %{state | used: used}
  end

  defp disconnect(%{client: nil} = state), do: state

  defp disconnect(%{client: client} = state) do
    Supervisor.stop(client)
    %{state | client: nil}
  catch
    :exit, _reason -> %{state | client: nil}
  end

  defp retry_later(%{server: server, retry: retry} = state, reason) do
    Logger.warning(
      "#{show(server)} is down: #{inspect(reason)}. " <>
        "Trying again in #{div(retry, 1000)}s."
    )

    Process.send_after(self(), :connect, retry)
    %{state | retry: min(retry * 2, @last_retry)}
  end

  defp show(%Server{owner: owner} = server) when owner in [nil, "deployment"],
    do: "The MCP server #{server.name}"

  defp show(%Server{owner: owner} = server), do: "#{owner}'s MCP server #{Server.prefix(server)}"

  defp listen_for_changes(state) do
    handler = handler(state)

    :telemetry.attach(
      handler,
      [:anubis_mcp, :client, :notification],
      &__MODULE__.handle_event/4,
      {self(), client(state.server, state.who)}
    )
  end

  defp handler(%{server: server, who: who}), do: {__MODULE__, server.mcp, server.name, who}

  defp who(context) do
    case Wardrik.Context.acting_for(context) do
      %Wardrik.Principal{id: id} -> id
      nil -> ""
    end
  end

  defp hash(nil), do: nil
  defp hash(token), do: :erlang.phash2(token)

  defp version do
    vsn = Application.spec(:wardrik, :vsn)
    to_string(vsn)
  end
end
