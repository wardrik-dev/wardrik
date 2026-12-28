defmodule Wardrik.Workers.Endpoint do
  @options [
    url: [
      type: {:custom, __MODULE__, :check_url, []},
      required: true,
      doc: """
      Where your app serves its tools, such as `"https://shop.example.com/wardrik/tools"`. The URL
      must be `https`, or `http` at a host that `Wardrik.HTTPHosts` allows.
      """
    ],
    secret: [
      type:
        {:or,
         [
           :string,
           {:tuple, [{:in, [:secret]}, :string]},
           {:list, {:or, [:string, {:tuple, [{:in, [:secret]}, :string]}]}}
         ]},
      required: true,
      doc: """
      Signs each request with a [Standard Webhooks](https://www.standardwebhooks.com/) signature. A
      string, such as `"whsec_..."`, or `{:secret, name}` from the deployment's secrets. A list
      signs with each secret, so that you can rotate: list the new secret and the old one, change
      your app to the new one, then remove the old one.
      """
    ],
    scope: [
      type: {:struct, Wardrik.Scope},
      required: true,
      doc: """
      Who the worker is, such as `MyApp.AgentRuntime.as("app:shop")`. It serves the agents that
      your authorizer lets this scope `agent.serve`.
      """
    ],
    authenticator: [
      type: :mod_arg,
      doc: """
      A `Wardrik.HTTP.Authenticator` whose `c:Wardrik.HTTP.Authenticator.name_principal/2` names
      each call's principal in `_meta.principal`. Without it, `_meta.principal` carries the
      principal's ID.
      """
    ]
  ]

  # The moduledoc lists the options from the schema above.
  # credo:disable-for-next-line Credo.Check.Readability.StrictModuleLayout
  @moduledoc """
  A tool worker that your app serves at a URL. Wardrik posts each message to the URL, and the app
  answers it in the HTTP response, so the app holds no connection to Wardrik.

      Wardrik.start_link(
        name: MyApp.AgentRuntime,
        workers: [
          shop: [
            url: "https://shop.example.com/wardrik/tools",
            secret: {:secret, "SHOP_WORKER_SECRET"},
            scope: Wardrik.as(MyApp.AgentRuntime, "app:shop")
          ]
        ]
      )

  Each message is one MCP JSON-RPC request. The tool workers' socket carries the same requests. See
  `Wardrik.HTTP.Worker`. Wardrik sends `tools/list` and `tools/call`, and the app answers each with
  a JSON-RPC response as `application/json`. The tools, their `_meta`, confirmations, labels, costs,
  timeouts and the rules for lost calls work the same way for an endpoint and for a connected
  worker. See `Wardrik.Workers`.

  Each request carries a [Standard Webhooks](https://www.standardwebhooks.com/) signature in the
  headers `webhook-id`, `webhook-timestamp` and `webhook-signature`. The app checks the signature
  and refuses a request signed more than five minutes ago. `webhook-id` is new for each request. A
  call that Wardrik sends again keeps its `_meta.idempotencyKey`.

  ## Listing the tools

  Wardrik lists the endpoint's tools as it starts, every five minutes after, on `list_again/1`, and
  after the app answers a call with error `-32602`, the code for a tool it doesn't know. If a
  listing fails, Wardrik keeps the tools it listed last, and tries again after 5 seconds, then 10,
  and so on up to five minutes.

  ## What each answer means

    1. `200` with a JSON-RPC result: the call's answer.
    2. `200` with a JSON-RPC error: the worker refused the call. The call goes to the next worker
       that offers the tool, and the model reads the error only if every worker refuses.
    3. `503`, or a connection that is refused: the call didn't run. The call goes to the next
       worker that offers the tool. If none does, it raises `Wardrik.Tool.UnavailableError`, so
       the agent's `:retries` apply.
    4. Another `5xx`, a `200` whose body isn't JSON, or a connection that breaks before the
       answer: the call may have run. It is retried if the tool is read-only or idempotent.
       Otherwise it waits on a person as `:in_doubt`.
    5. Any other status: the worker refused the call. The status is its reason.

  When Wardrik stops waiting on a call, it closes the call's connection. Answer each call within
  the tool's timeout, 60 seconds unless the tool's `_meta.timeoutMs` says otherwise.

  ## Processes

  Each node runs one `Wardrik.Workers.Endpoint` for each endpoint, beside a `Task.Supervisor` for
  its calls and listings and a pool of connections to its URL. The three restart together, and a
  call waiting on them counts as lost.

  Each call holds one connection while the app runs the tool, so the pool opens up to
  1,000 connections on each node, as calls need them. A call beyond that waits for a
  connection to free, for as long as the tool's timeout allows. If the timeout passes first, the
  call counts as lost.

  The pool closes a connection that has been idle for one second, before common servers close
  idle connections themselves, so that a call is never sent on a connection that the app is
  closing. A call sent on such a connection would count as lost.

  ## Options

  #{NimbleOptions.docs(@options)}
  """

  use GenServer

  alias Wardrik.HTTP.Authenticator
  alias Wardrik.Instance
  alias Wardrik.Triggers.Webhook
  alias Wardrik.Workers

  require Logger

  @list_every :timer.minutes(5)
  @first_retry :timer.seconds(5)
  @pages 20
  @connections 1_000
  @idle_ms 1_000
  @unknown_tool -32_602
  @unreached [:econnrefused, :nxdomain, :ehostunreach, :enetunreach]

  @derive {Inspect, only: [:name, :url, :scope]}
  @enforce_keys [:name, :url, :secrets, :scope, :name_principal]
  defstruct @enforce_keys

  @type secret() :: String.t() | {:secret, String.t()}

  @type t() :: %__MODULE__{
          name: atom(),
          url: String.t(),
          secrets: [secret(), ...],
          scope: Wardrik.Scope.t(),
          name_principal: (Authenticator.Name.t() -> String.t())
        }

  @doc "Returns the `NimbleOptions` schema of one endpoint's options."
  @spec schema() :: keyword()
  def schema, do: @options

  @doc "Returns the endpoint `name` from its validated options."
  @spec new(atom(), keyword()) :: t()
  def new(name, opts) do
    %__MODULE__{
      name: name,
      url: Keyword.fetch!(opts, :url),
      secrets: read_secret_names(opts),
      scope: Keyword.fetch!(opts, :scope),
      name_principal: build_name(opts[:authenticator])
    }
  end

  defp read_secret_names(opts) do
    opts
    |> Keyword.fetch!(:secret)
    |> List.wrap()
  end

  defp build_name(nil), do: fn %Authenticator.Name{principal: principal} -> principal end
  defp build_name(authenticator), do: Authenticator.build_name(authenticator)

  @doc false
  @spec check_url(term()) :: {:ok, String.t()} | {:error, String.t()}
  def check_url(url) when is_binary(url) do
    url
    |> URI.parse()
    |> read_url(url)
  end

  def check_url(url), do: {:error, "expected a URL, got: #{inspect(url)}"}

  defp read_url(%URI{scheme: scheme, host: host}, url)
       when scheme in ["http", "https"] and host not in [nil, ""],
       do: {:ok, url}

  defp read_url(_uri, url), do: {:error, "#{url} isn't an http or https URL with a host."}

  @doc """
  Has each endpoint of `instance` on this node list its tools again, as after a change to the app.
  """
  @spec list_again(atom() | Wardrik.t()) :: :ok
  def list_again(instance) do
    wardrik = Instance.fetch!(instance)

    for endpoint <- wardrik.workers,
        name = name(endpoint),
        pid = Process.whereis(name),
        is_pid(pid),
        do: send(pid, :list)

    :ok
  end

  @doc """
  Returns what each endpoint of `instance` on this node offers: its `name`, its `url`, the names of
  the `tools` it listed last, and `problem`, why its last listing failed, or `nil`.
  """
  @spec list(atom() | Wardrik.t()) :: [
          %{name: atom(), url: String.t(), tools: [String.t()], problem: String.t() | nil}
        ]
  def list(instance) do
    wardrik = Instance.fetch!(instance)
    Enum.map(wardrik.workers, &GenServer.call(name(&1), :describe))
  end

  @doc false
  @spec name(t()) :: atom()
  def name(%__MODULE__{scope: scope, name: name}),
    do: Module.concat([Instance.name(scope.wardrik), Workers.Endpoint, name])

  @doc false
  @spec pool(t()) :: {module(), keyword()}
  def pool(endpoint) do
    pools = %{default: [size: @connections, count: 1, conn_max_idle_time: @idle_ms]}
    {Finch, name: finch(endpoint), pools: pools}
  end

  defp finch(endpoint) do
    endpoint
    |> name()
    |> Module.concat(Finch)
  end

  @doc false
  @spec tasks(t()) :: atom()
  def tasks(endpoint) do
    endpoint
    |> name()
    |> Module.concat(Tasks)
  end

  @doc false
  @spec start_link(t()) :: GenServer.on_start()
  def start_link(%__MODULE__{} = endpoint),
    do: GenServer.start_link(__MODULE__, endpoint, name: name(endpoint))

  @doc false
  @spec child_spec(t()) :: Supervisor.child_spec()
  def child_spec(%__MODULE__{} = endpoint),
    do: %{id: {__MODULE__, endpoint.name}, start: {__MODULE__, :start_link, [endpoint]}}

  @impl GenServer
  def init(endpoint) do
    state = %{
      endpoint: endpoint,
      tasks: tasks(endpoint),
      since: System.system_time(),
      tools: [],
      problem: nil,
      listing: nil,
      timer: nil,
      retry: @first_retry,
      calls: %{}
    }

    {:ok, state, {:continue, :list}}
  end

  @impl GenServer
  def handle_continue(:list, state), do: {:noreply, start_listing(state)}

  @impl GenServer
  def handle_call(:describe, _from, state) do
    names = Enum.map(state.tools, fn tool -> tool["name"] end)

    description = %{
      name: state.endpoint.name,
      url: state.endpoint.url,
      tools: names,
      problem: state.problem
    }

    {:reply, description, state}
  end

  @impl GenServer
  def handle_info(:list, state), do: {:noreply, start_listing(state)}

  def handle_info({Workers, :call, {caller, _ref} = call, name, arguments, meta}, state) do
    endpoint = state.endpoint
    meta = Map.replace_lazy(meta, "principal", &name_principal(endpoint, &1))
    params = %{"name" => name, "arguments" => arguments, "_meta" => meta}
    task = Task.Supervisor.async_nolink(state.tasks, fn -> call_tool(endpoint, call, params) end)
    watch = Process.monitor(caller)
    {:noreply, put_in(state.calls[task.ref], %{call: call, watch: watch, pid: task.pid})}
  end

  def handle_info({Workers, :cancel, call}, state),
    do: {:noreply, stop_call(state, fn entry -> entry.call == call end)}

  def handle_info({ref, result}, %{listing: ref} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, finish_listing(%{state | listing: nil}, result)}
  end

  def handle_info({ref, result}, state) when is_map_key(state.calls, ref) do
    Process.demonitor(ref, [:flush])
    {entry, calls} = Map.pop(state.calls, ref)
    Process.demonitor(entry.watch, [:flush])
    {:noreply, handle_result(%{state | calls: calls}, result)}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{listing: ref} = state),
    do:
      {:noreply, finish_listing(%{state | listing: nil}, {:error, Exception.format_exit(reason)})}

  def handle_info({:DOWN, ref, :process, _pid, _reason}, state)
      when is_map_key(state.calls, ref) do
    {entry, calls} = Map.pop(state.calls, ref)
    Process.demonitor(entry.watch, [:flush])
    :ok = Workers.refuse(entry.call, :lost)
    {:noreply, %{state | calls: calls}}
  end

  def handle_info({:DOWN, watch, :process, _caller, _reason}, state),
    do: {:noreply, stop_call(state, fn entry -> entry.watch == watch end)}

  def handle_info(_message, state), do: {:noreply, state}

  defp name_principal(endpoint, principal),
    do: endpoint.name_principal.(%Authenticator.Name{scope: endpoint.scope, principal: principal})

  defp stop_call(state, entry?) do
    case Enum.find(state.calls, fn {_ref, entry} -> entry?.(entry) end) do
      {ref, entry} ->
        Process.demonitor(ref, [:flush])
        Process.demonitor(entry.watch, [:flush])
        _stopped = Task.Supervisor.terminate_child(state.tasks, entry.pid)
        %{state | calls: Map.delete(state.calls, ref)}

      nil ->
        state
    end
  end

  defp handle_result(state, :unknown_tool), do: start_listing(state)
  defp handle_result(state, :ok), do: state

  defp start_listing(%{listing: nil} = state) do
    endpoint = state.endpoint

    task =
      Task.Supervisor.async_nolink(state.tasks, fn -> read_tools(endpoint) end)

    %{state | listing: task.ref}
  end

  defp start_listing(state), do: state

  defp finish_listing(state, {:ok, tools}) do
    :ok = Workers.offer(state.endpoint.scope, tools, since: state.since)
    schedule(%{state | tools: tools, problem: nil, retry: @first_retry}, @list_every)
  end

  defp finish_listing(state, {:error, problem}) do
    Logger.warning("The tool worker #{state.endpoint.name} didn't list its tools: #{problem}")
    retry = min(state.retry * 2, @list_every)
    schedule(%{state | problem: problem, retry: retry}, state.retry)
  end

  defp schedule(state, after_ms) do
    _cancelled = state.timer && Process.cancel_timer(state.timer)
    %{state | timer: Process.send_after(self(), :list, after_ms)}
  end

  defp read_tools(endpoint) do
    with {:ok, secrets} <- read_secrets(endpoint) do
      endpoint
      |> build_target(secrets)
      |> list_page(nil, @pages, [])
    end
  end

  @doc """
  Lists the tools at `url` and signs each request with `secrets`. An endpoint lists its tools the
  same way. The list follows `nextCursor` for up to #{@pages} pages. Checks such as
  `wardrik doctor` use it.

      Wardrik.Workers.Endpoint.list_tools("https://shop.example.com/wardrik/tools", ["whsec_..."])
      #=> {:ok, [%{"name" => "refund_order", ...}]}
  """
  @spec list_tools(String.t(), [String.t(), ...]) :: {:ok, [map()]} | {:error, String.t()}
  def list_tools(url, secrets),
    do: list_page(%{url: url, secrets: secrets, finch: []}, nil, @pages, [])

  defp build_target(endpoint, secrets),
    do: %{
      url: endpoint.url,
      secrets: secrets,
      finch: [name: finch(endpoint), pool_timeout: :infinity]
    }

  defp list_page(_target, _cursor, 0, listed), do: {:ok, listed}

  defp list_page(target, cursor, pages, listed) do
    params = if cursor, do: %{"cursor" => cursor}, else: %{}

    target
    |> post("tools/list", params)
    |> read_list(target, pages, listed)
  end

  defp read_list({:ok, %Req.Response{status: 200, body: body}}, target, pages, listed) do
    case JSON.decode(body) do
      {:ok, %{"result" => %{"tools" => tools} = result}} when is_list(tools) ->
        next_page(result["nextCursor"], target, pages, listed ++ tools)

      _unreadable ->
        {:error, "its answer to tools/list has no list of tools."}
    end
  end

  defp read_list({:ok, %Req.Response{status: status}}, _target, _pages, _listed),
    do: {:error, "its URL answered #{status}."}

  defp read_list({:error, exception}, _target, _pages, _listed),
    do: {:error, Exception.message(exception)}

  defp next_page(cursor, target, pages, listed) when is_binary(cursor),
    do: list_page(target, cursor, pages - 1, listed)

  defp next_page(_cursor, _target, _pages, listed), do: {:ok, listed}

  defp call_tool(endpoint, call, params) do
    endpoint
    |> post_call(params)
    |> deliver(call)
  end

  defp post_call(endpoint, params) do
    with {:ok, secrets} <- read_secrets(endpoint) do
      endpoint
      |> build_target(secrets)
      |> post("tools/call", params)
    end
  end

  defp deliver(result, call) do
    case result do
      {:ok, %Req.Response{status: 200, body: body}} ->
        answer_body(call, body)

      {:ok, %Req.Response{status: 503}} ->
        Workers.refuse(call, :unavailable)

      {:ok, %Req.Response{status: status}} when status >= 500 ->
        Workers.refuse(call, :lost)

      {:ok, %Req.Response{status: status}} ->
        Workers.answer(call, fail("The tool worker's URL answered #{status}."))

      {:error, %Req.TransportError{reason: reason}} when reason in @unreached ->
        Workers.refuse(call, :unavailable)

      {:error, problem} when is_binary(problem) ->
        Workers.answer(call, fail(problem))

      {:error, _exception} ->
        Workers.refuse(call, :lost)
    end
  end

  defp answer_body(call, body) do
    case JSON.decode(body) do
      {:ok, %{"error" => %{"code" => @unknown_tool}} = message} ->
        :ok = Workers.answer(call, message)
        :unknown_tool

      {:ok, message} ->
        Workers.answer(call, message)

      {:error, _reason} ->
        Workers.refuse(call, :lost)
    end
  end

  defp fail(message), do: %{"error" => %{"code" => -32_603, "message" => message}}

  defp post(%{url: url, secrets: secrets, finch: finch}, method, params) do
    id = System.unique_integer([:positive])
    message = %{"jsonrpc" => "2.0", "id" => id, "method" => method, "params" => params}
    body = JSON.encode!(message)
    headers = [{"content-type", "application/json"} | Webhook.sign(secrets, body, [])]

    Req.post(url,
      finch: finch,
      body: body,
      headers: headers,
      decode_body: false,
      retry: false,
      receive_timeout: :infinity
    )
  end

  defp read_secrets(%__MODULE__{scope: scope, secrets: secrets}) do
    wardrik = Instance.fetch!(scope.wardrik)
    read = Enum.map(secrets, &Wardrik.Vault.Lookup.read(wardrik, &1))

    if Enum.all?(read, &match?({:ok, value} when is_binary(value), &1)),
      do: {:ok, Enum.map(read, fn {:ok, value} -> value end)},
      else: {:error, "The deployment hasn't sealed the tool worker's secret."}
  end
end
