defmodule Wardrik.HTTP.Worker do
  @moduledoc """
  The tool workers' WebSocket at `GET /v1/workers`. Wardrik is the MCP client over it.

  `Wardrik.Workers` introduces tool workers, and [HTTP](http.md) introduces the endpoint.

  A worker is an MCP server that connects in. It serves the agents your authorizer lets it
  `agent.serve`. Messages are JSON-RPC 2.0, one per text frame, following MCP `2025-06-18`:

      {"jsonrpc": "2.0", "id": 3, "method": "tools/call",
       "params": {"name": "refund_order", "arguments": {"order": "A1"},
                  "_meta": {"agent": "agt_1", "run": "4bf92f35...",
                            "principal": "user_42", "idempotencyKey": "call_1",
                            "metadata": {"account": "acct_7"}}}}

    1. Wardrik sends `initialize`, then `notifications/initialized`.
    2. Wardrik sends `tools/list`. Send `notifications/tools/list_changed` to be listed again.
       Give a tool that takes longer than 60 seconds `_meta.timeoutMs`, in milliseconds. Give a
       tool whose answers need more than 64 KiB `_meta.maxResultBytes`.
       To serve an app policy instead of a tool, list the patterns of the calls it decides as
       `_meta.policy`. See "App policies" in `Wardrik.Workers`.
    3. Wardrik sends `tools/call` for each call. Answer with a `CallToolResult`, and its cost as
       `_meta.costUsd`. To ask a person to confirm the call first, answer with `isError: true` and
       the text the person reads as `_meta.confirmation`. If the person approves, Wardrik sends the
       call again with the same `idempotencyKey` and `_meta.confirmed: true`. To make the person
       type a phrase as well, give it as `_meta.phrase`. See `Wardrik.Workers`.
    4. Wardrik sends `notifications/cancelled` when it stops waiting on a call.
    5. To stop, send `notifications/tools/list_changed`, answer the `tools/list` that follows
       with no tools, then send `ping`. Answer each call that arrives before Wardrik answers the
       `ping` with a JSON-RPC error, which sends the call to another worker. Wardrik sends no call
       after it answers the `ping`. Answer the calls that are running, then close the connection.

    * Wardrik sends a worker calls only for the tools in the worker's last `tools/list`. It sends a
      call for any other tool to the next worker that offers it.

    * Each call's `_meta.principal` is what the authenticator's
      `c:Wardrik.HTTP.Authenticator.name_principal/2` returns for the principal the call acts for.
    * Agents name the tools `workers/<name>`. A tool without `readOnlyHint` counts as one that
      changes things.
    * Wardrik authenticates the request again before it sends each call. If that fails, the worker
      doesn't get the call, Wardrik sends the call to the next worker that offers the tool, and
      Wardrik closes the socket with `1008`.
    * Wardrik pings every `:keepalive` milliseconds, and authenticates again at every 4th ping, so
      every minute at the default. It closes with `1008` if that fails. An idle worker whose
      token is revoked is closed within that time, and it gets no call after the revocation.
    * A ping also collects the connection's garbage if the worker sent 16 KiB or more since the
      last collection. The connection process keeps what its last message left, such as a large
      call result, until it collects, and a process that waits collects only when it hibernates.
      The ping and its pong come at least every `:keepalive` milliseconds, so the connection never
      waits long enough to hibernate.
  """

  @behaviour WebSock

  @protocol "2025-06-18"
  @authenticate_every 4
  @collect_bytes 16_384
  @refused "The worker's credentials no longer work, so the call didn't run."

  @enforce_keys [:scope, :alive?, :keepalive, :name, :offer, :since]
  defstruct [
    :scope,
    :alive?,
    :keepalive,
    :name,
    :offer,
    :since,
    next: 1,
    pending: %{},
    listed: MapSet.new(),
    pings: 0,
    received: 0
  ]

  @impl WebSock
  def init(%{scope: scope, alive?: alive?, keepalive: keepalive, name: name, offer: offer}) do
    state = %__MODULE__{
      scope: scope,
      alive?: alive?,
      keepalive: keepalive,
      name: name,
      offer: offer,
      since: System.system_time()
    }

    keep_alive(state)

    params = %{
      "protocolVersion" => @protocol,
      "capabilities" => %{},
      "clientInfo" => %{"name" => "wardrik", "version" => version()}
    }

    {frame, state} = request(state, "initialize", params, :initialize)
    {:push, frame, state}
  end

  @impl WebSock
  def handle_in({text, [opcode: :text]}, state) do
    state = %{state | received: state.received + byte_size(text)}

    case JSON.decode(text) do
      {:ok, message} -> handle_receive(message, state)
      {:error, _reason} -> {:ok, state}
    end
  end

  def handle_in(_frame, state), do: {:ok, state}

  @impl WebSock
  def handle_info({Wardrik.Workers, :call, call, name, arguments, meta}, state) do
    case state.alive?.() do
      true -> list_call(state, call, name, arguments, meta)
      false -> refuse_call(state, call)
    end
  end

  def handle_info({Wardrik.Workers, :cancel, call}, state),
    do: cancel(state, &match?({^call, _monitor}, &1), "The deployment stopped waiting for it.")

  def handle_info({:DOWN, monitor, :process, _caller, _reason}, state),
    do: cancel(state, &match?({_call, ^monitor}, &1), "The call was stopped.")

  def handle_info(:keepalive, state) do
    state = %{state | pings: state.pings + 1}

    case rem(state.pings, @authenticate_every) do
      0 -> authenticate_again(state)
      _between -> ping(state)
    end
  end

  def handle_info(_message, state), do: {:ok, state}

  defp authenticate_again(state) do
    case state.alive?.() do
      true -> ping(state)
      false -> close(state)
    end
  end

  defp close(state), do: {:stop, :normal, {1008, "The request no longer authenticates."}, state}

  defp refuse_call(state, call) do
    :ok =
      state.scope.server.answer(call, %{"error" => %{"code" => -32_603, "message" => @refused}})

    close(state)
  end

  defp list_call(state, call, name, arguments, meta) do
    state.listed
    |> MapSet.member?(name)
    |> send_call(call, name, arguments, meta, state)
  end

  defp send_call(false, call, name, _arguments, _meta, state) do
    refusal = %{"error" => %{"code" => -32_602, "message" => "The worker lists no tool #{name}."}}
    :ok = state.scope.server.answer(call, refusal)
    {:ok, state}
  end

  defp send_call(true, {caller, _ref} = call, name, arguments, meta, state) do
    meta = Map.replace_lazy(meta, "principal", state.name)
    params = %{"name" => name, "arguments" => arguments, "_meta" => meta}
    {frame, state} = request(state, "tools/call", params, {call, Process.monitor(caller)})
    {:push, frame, state}
  end

  defp ping(state) do
    state = collect(state, state.received >= @collect_bytes)
    keep_alive(state)
    {:push, {:ping, ""}, state}
  end

  defp collect(state, true) do
    :erlang.garbage_collect()
    %{state | received: 0}
  end

  defp collect(state, false), do: state

  defp handle_receive(%{"method" => "notifications/tools/list_changed"}, state) do
    {frame, state} = request(state, "tools/list", %{}, :list)
    {:push, frame, state}
  end

  defp handle_receive(%{"method" => "ping", "id" => id}, state),
    do: {:push, response(id, %{"result" => %{}}), state}

  defp handle_receive(%{"method" => _method, "id" => id}, state),
    do:
      {:push, response(id, %{"error" => %{"code" => -32_601, "message" => "Method not found"}}),
       state}

  defp handle_receive(%{"id" => id} = message, state) when is_map_key(state.pending, id) do
    {purpose, pending} = Map.pop(state.pending, id)
    answer(purpose, message, %{state | pending: pending})
  end

  defp handle_receive(_message, state), do: {:ok, state}

  defp answer(:initialize, %{"result" => _result}, state) do
    {list, state} = request(state, "tools/list", %{}, :list)
    {:push, [notification("notifications/initialized", %{}), list], state}
  end

  defp answer(:initialize, _refused, state), do: {:stop, :normal, state}

  defp answer(:list, %{"result" => %{"tools" => tools}}, state) when is_list(tools) do
    offer = %Wardrik.Server.Offer{scope: state.scope, tools: tools, since: state.since}
    {module, function, args} = state.offer
    :ok = apply(module, function, [offer | args])
    {:ok, %{state | listed: list_names(tools)}}
  end

  defp answer(:list, _refused, state), do: {:ok, state}

  defp answer({call, monitor}, message, state) do
    Process.demonitor(monitor, [:flush])
    :ok = state.scope.server.answer(call, message)
    {:ok, state}
  end

  defp list_names(tools), do: for(%{"name" => name} <- tools, into: MapSet.new(), do: name)

  defp cancel(state, call?, reason) do
    case Enum.find(state.pending, fn {_id, purpose} -> call?.(purpose) end) do
      {id, {_call, monitor}} ->
        Process.demonitor(monitor, [:flush])

        cancelled =
          notification("notifications/cancelled", %{"requestId" => id, "reason" => reason})

        {:push, cancelled, %{state | pending: Map.delete(state.pending, id)}}

      nil ->
        {:ok, state}
    end
  end

  defp request(state, method, params, purpose) do
    id = state.next
    message = %{"jsonrpc" => "2.0", "id" => id, "method" => method, "params" => params}

    {{:text, JSON.encode!(message)},
     %{state | next: id + 1, pending: Map.put(state.pending, id, purpose)}}
  end

  defp notification(method, params),
    do: {:text, JSON.encode!(%{"jsonrpc" => "2.0", "method" => method, "params" => params})}

  defp response(id, body) do
    message = Map.merge(%{"jsonrpc" => "2.0", "id" => id}, body)
    {:text, JSON.encode!(message)}
  end

  defp keep_alive(state), do: Process.send_after(self(), :keepalive, state.keepalive)

  defp version do
    vsn = Application.spec(:wardrik, :vsn)
    to_string(vsn)
  end
end
