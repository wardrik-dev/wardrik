defmodule Wardrik.HTTP.Worker do
  @moduledoc """
  The tool workers' WebSocket at `GET /v1/workers`. Wardrik is the MCP client over it.

  A worker is an MCP server that connects in. It serves the agents your authorizer lets it
  `agent.serve`. Messages are JSON-RPC 2.0, one per text frame, as MCP `2025-06-18` says:

      {"jsonrpc": "2.0", "id": 3, "method": "tools/call",
       "params": {"name": "refund_order", "arguments": {"order": "A1"},
                  "_meta": {"agent": "agt_1", "run": "4bf92f35...",
                            "principal": "user_42", "idempotencyKey": "call_1"}}}

    1. Wardrik sends `initialize`, then `notifications/initialized`.
    2. Wardrik sends `tools/list`. Send `notifications/tools/list_changed` to be listed again.
       Give a tool that takes longer than 60 seconds `_meta.timeoutMs`, in milliseconds. Give a
       tool whose answers need more than 64 KiB `_meta.maxResultBytes`.
    3. Wardrik sends `tools/call` for each call. Answer with a `CallToolResult`, and its cost as
       `_meta.costUsd`.
    4. Wardrik sends `notifications/cancelled` when it stops waiting on a call.

  A worker that answers app rules lists their names as `_meta.app_rules` in its `initialize`
  result, and sends `notifications/app_rules/list_changed` with `{"app_rules": [...]}` when the
  list changes. Wardrik sends `calls/decide` with the protocol's `call_decide` body for each call
  that an app rule decides, and the worker answers with the protocol's `call_decision` body. See
  `Wardrik.Policy.AppRule`.

    * Agents name the tools `workers/<name>`. A tool without `readOnlyHint` counts as one that
      changes things.
    * Wardrik pings every `:keepalive` milliseconds and authenticates again. It closes with `1008`
      if that fails.
  """

  @behaviour WebSock

  @protocol "2025-06-18"

  @enforce_keys [:scope, :alive?, :keepalive]
  defstruct [:scope, :alive?, :keepalive, next: 1, pending: %{}]

  @impl WebSock
  def init(%{scope: scope, alive?: alive?, keepalive: keepalive}) do
    state = %__MODULE__{scope: scope, alive?: alive?, keepalive: keepalive}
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
    case JSON.decode(text) do
      {:ok, message} -> handle_receive(message, state)
      {:error, _reason} -> {:ok, state}
    end
  end

  def handle_in(_frame, state), do: {:ok, state}

  @impl WebSock
  def handle_info({Wardrik.Workers, :call, {caller, _ref} = call, name, arguments, meta}, state) do
    params = %{"name" => name, "arguments" => arguments, "_meta" => meta}
    {frame, state} = request(state, "tools/call", params, {call, Process.monitor(caller)})
    {:push, frame, state}
  end

  def handle_info({Wardrik.Workers, :decide, {caller, _ref} = call, body}, state) do
    {frame, state} = request(state, "calls/decide", body, {call, Process.monitor(caller)})
    {:push, frame, state}
  end

  def handle_info({Wardrik.Workers, :cancel, call}, state),
    do: cancel(state, &match?({^call, _monitor}, &1), "The deployment stopped waiting for it.")

  def handle_info({:DOWN, monitor, :process, _caller, _reason}, state),
    do: cancel(state, &match?({_call, ^monitor}, &1), "The call was stopped.")

  def handle_info(:keepalive, state) do
    case state.alive?.() do
      true -> ping(state)
      false -> {:stop, :normal, {1008, "The request no longer authenticates."}, state}
    end
  end

  def handle_info(_message, state), do: {:ok, state}

  defp ping(state) do
    keep_alive(state)
    {:push, {:ping, ""}, state}
  end

  defp handle_receive(%{"method" => "notifications/tools/list_changed"}, state) do
    {frame, state} = request(state, "tools/list", %{}, :list)
    {:push, frame, state}
  end

  defp handle_receive(%{"method" => "notifications/app_rules/list_changed"} = message, state) do
    names = read_app_rules(message["params"])
    :ok = state.scope.server.offer_app_rules(state.scope, names)
    {:ok, state}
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

  defp answer(:initialize, %{"result" => result}, state) do
    :ok = offer_app_rules(state, result)
    {list, state} = request(state, "tools/list", %{}, :list)
    {:push, [notification("notifications/initialized", %{}), list], state}
  end

  defp answer(:initialize, _refused, state), do: {:stop, :normal, state}

  defp answer(:list, %{"result" => %{"tools" => tools}}, state) when is_list(tools) do
    :ok = state.scope.server.offer(state.scope, tools)
    {:ok, state}
  end

  defp answer(:list, _refused, state), do: {:ok, state}

  defp answer({call, monitor}, message, state) do
    Process.demonitor(monitor, [:flush])
    :ok = state.scope.server.answer(call, message)
    {:ok, state}
  end

  defp offer_app_rules(state, %{"_meta" => meta}) do
    names = read_app_rules(meta)
    offer_names(state, names)
  end

  defp offer_app_rules(_state, _result), do: :ok

  defp offer_names(_state, []), do: :ok
  defp offer_names(state, names), do: state.scope.server.offer_app_rules(state.scope, names)

  defp read_app_rules(%{"app_rules" => names}) when is_list(names),
    do: Enum.filter(names, &is_binary/1)

  defp read_app_rules(_params), do: []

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
