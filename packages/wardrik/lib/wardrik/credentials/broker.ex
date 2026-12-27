defmodule Wardrik.Credentials.Broker do
  @options [
    url: [type: :string, required: true, doc: "Where Wardrik asks for credentials."],
    secret: [
      type: {:or, [:string, {:tuple, [{:in, [:secret]}, :string]}]},
      required: true,
      doc: """
      Signs requests both ways, as [Standard Webhooks](https://www.standardwebhooks.com/)
      specifies. A string, as `"whsec_..."`, or `{:secret, name}` from the deployment's secrets.
      """
    ],
    credentials: [
      type: {:list, :string},
      default: [],
      doc: """
      The credentials the broker answers, by name or glob, as `["gmail", "team-*"]`. Wardrik's
      vault answers the rest.
      """
    ],
    app_rules: [
      type: {:list, :string},
      default: [],
      doc: """
      The app rules the broker answers, by name, as `["refunds"]`. A policy names its app rules in
      `app_rules`. See `Wardrik.Policy.AppRule`.
      """
    ],
    req_options: [type: :keyword_list, default: [], doc: "Merged into each `Req` request."]
  ]

  # The moduledoc lists the options from the schema above.
  # credo:disable-for-next-line Credo.Check.Readability.StrictModuleLayout
  @moduledoc """
  Asks a service of your own for credentials, in place of Wardrik's vault, and for the decisions
  of app rules.

      Wardrik.start_link(
        name: MyApp.AgentRuntime,
        broker: [
          url: "https://broker.internal/credentials",
          secret: {:secret, "BROKER_SECRET"},
          credentials: ["gmail", "github"]
        ]
      )

  For each call that needs a credential the broker answers, Wardrik posts:

      {"type": "credential", "credential": "gmail", "principal": "acme/@maria",
       "agent": "triage", "call": "call_1", "refused": false}

  `principal` names who the call acts for. When a person sent the latest message the agent is
  answering, it is that person, even if the agent belongs to someone else. Otherwise it is the
  agent's owner, as for scheduled runs, webhooks, notices and answers from agents it delegated
  to. See `Wardrik.Context.acting_for/1`.

  `refused` is `true` when the service refused the last token the broker gave. The broker
  answers `200` with one of:

    * `{"token": "...", "expires_in": 3600}` - the call goes ahead. Without `expires_in`, the
      broker is asked again on the next call.
    * `{"url": "https://...", "headers": {"x-api-key": "..."}, "expires_in": 3600}` - the same,
      for an MCP server each user reaches at a URL of their own, or with headers of their own.
      Either may come alone or with `token`. See `Wardrik.Credentials.Endpoint`.
    * `{"authorize": "https://..."}` - the call waits on that link, as for a sign-in.
    * `{"error": "..."}` - the call fails with that message.

  The broker tells Wardrik when something changes, at `Wardrik.Hook.broker/2` (over HTTP,
  `POST /v1/broker`), with a signed body:

    * `{"type": "granted", "credential": "gmail", "principal": "acme/@maria"}` - the calls
      waiting on it carry on.
    * `{"type": "revoked", ...}` - Wardrik forgets the token and closes MCP connections that use
      it.

  While a call waits on a link, Wardrik asks the broker again every 30 seconds, with the same
  request. When the broker answers a token or an error, the call carries on. So a broker that
  can't reach Wardrik, such as one on another network, doesn't need to send `granted`. Wardrik
  stops asking when the agent's `approval_timeout` has passed.

  Tokens are kept in memory only, for each agent, until `expires_in`.

  The broker can also list MCP servers. See `list_servers/1`.

  ## App rules

  Before a call to a tool that an app rule in `:app_rules` decides, Wardrik posts the protocol's
  `call_decide` body with `"type": "decide"`:

      {"type": "decide", "app_rule": "refunds", "agent": "agt_1", "labels": [],
       "call": {"id": "call_1", "name": "stripe/create_refund", "arguments": {"amount": 12000}},
       "principal": {"id": "acme/@maria"}}

  The broker answers `200` with the protocol's `call_decision` body, such as
  `{"effect": "ask", "message": "Refunds over $100 need a person."}`. Wardrik waits as long as the
  app rule's `timeout` and doesn't retry. See `Wardrik.Policy.AppRule`.

  ## Options

  #{NimbleOptions.docs(@options)}
  """

  @behaviour Wardrik.Credentials
  @behaviour Wardrik.Policy.AppRule

  use GenServer

  alias Wardrik.Credentials.Broker.Server
  alias Wardrik.Credentials.Endpoint
  alias Wardrik.Credentials.Request
  alias Wardrik.Policy.AppRule
  alias Wardrik.Policy.Name
  alias Wardrik.Principal
  alias Wardrik.Triggers.Webhook

  @doc false
  @spec schema() :: keyword()
  def schema, do: @options

  @ask_again_ms 30_000
  @longest_wait 259_200

  @doc false
  @spec child_spec(Wardrik.t()) :: Supervisor.child_spec()
  def child_spec(wardrik) do
    table = build_table_name(wardrik.name)

    %{
      id: __MODULE__,
      start: {GenServer, :start_link, [__MODULE__, wardrik.name, [name: table]]}
    }
  end

  @impl GenServer
  def init(instance) do
    table = build_table_name(instance)
    :ets.new(table, [:named_table, :public, read_concurrency: true])
    Process.send_after(self(), :ask_again, @ask_again_ms)
    {:ok, instance}
  end

  @impl GenServer
  def handle_info(:ask_again, instance) do
    ask_waiting(instance)
    Process.send_after(self(), :ask_again, @ask_again_ms)
    {:noreply, instance}
  end

  @impl GenServer
  def handle_call(:ask_again, _from, instance) do
    ask_waiting(instance)
    {:reply, :ok, instance}
  end

  @doc false
  @spec ask_again(Wardrik.t()) :: :ok
  def ask_again(%Wardrik{name: name}) do
    name
    |> build_table_name()
    |> GenServer.call(:ask_again)
  end

  @doc "Returns whether `wardrik` has a broker that answers the credential `name`."
  @spec answers?(Wardrik.t(), String.t()) :: boolean()
  def answers?(%Wardrik{broker: nil}, _name), do: false

  def answers?(%Wardrik{broker: %{credentials: globs}}, name) do
    globs
    |> Enum.map(&Name.glob/1)
    |> Enum.any?(&Name.glob?(&1, name))
  end

  @impl Wardrik.Credentials
  def resolve(%Request{name: name} = request, instance) do
    wardrik = Wardrik.Instance.fetch!(instance)

    if answers?(wardrik, name),
      do: fetch_from_broker(request, wardrik),
      else: call_fallback(wardrik.broker.fallback, :resolve, request)
  end

  @doc """
  Asks the broker for the MCP servers it lists, with a signed request whose body is
  `{"type": "servers"}`. The broker answers `200` with each server by name, and the seconds
  until Wardrik asks again:

      {"servers": {"gmail_work": {"credential": "gmail_work", "url": "https://...", "trusted": false}},
       "expires_in": 300}

  Each server needs `credential`. `url` and `trusted` may be left out. A server without
  `credential` is left out of the result. Without `expires_in`, or with less than 30 seconds,
  the result gives 300.

  Returns `{:error, message}` when the broker answers an error, answers no `servers`, or can't be
  reached. A broker that doesn't list servers can answer `{"error": "..."}`.
  """
  @spec list_servers(Wardrik.t()) ::
          {:ok, %{servers: [Server.t()], expires_in: pos_integer()}} | {:error, String.t()}
  def list_servers(%Wardrik{broker: nil}),
    do: {:error, "The deployment has no credential broker."}

  def list_servers(%Wardrik{} = wardrik) do
    body = JSON.encode!(%{type: "servers"})

    with {:ok, secret} <- fetch_secret(wardrik),
         {:ok, answer} <- post_to_broker(wardrik.broker, secret, body) do
      read_servers(answer)
    end
  end

  @doc "Returns whether `wardrik` has a broker that answers the app rule `name`."
  @spec answers_app_rule?(Wardrik.t(), String.t()) :: boolean()
  def answers_app_rule?(%Wardrik{broker: nil}, _name), do: false
  def answers_app_rule?(%Wardrik{broker: %{app_rules: names}}, name), do: name in names

  @doc """
  Asks the broker of the Wardrik named by `opts`' `:wardrik` to decide the call in `request`,
  waiting `opts`' `:timeout` milliseconds.
  """
  @impl AppRule
  def decide(%AppRule.Request{} = request, opts) do
    wardrik =
      opts
      |> Keyword.fetch!(:wardrik)
      |> Wardrik.Instance.fetch!()

    body =
      request
      |> AppRule.Request.to_json()
      |> Map.put("type", "decide")
      |> JSON.encode!()

    settings = %{wardrik.broker | req_options: decide_options(wardrik.broker, opts[:timeout])}

    with {:ok, secret} <- fetch_secret(wardrik),
         {:ok, answer} <- post_to_broker(settings, secret, body) do
      AppRule.Request.read_decision(answer)
    end
  end

  defp decide_options(broker, timeout),
    do: Keyword.merge(broker.req_options, retry: false, receive_timeout: timeout)

  @impl Wardrik.Credentials
  def report_refusal(%Request{principal: nil}, _instance), do: :ok

  def report_refusal(%Request{name: name} = request, instance) do
    wardrik = Wardrik.Instance.fetch!(instance)

    if answers?(wardrik, name) do
      table = build_table_name(wardrik.name)
      :ets.delete(table, build_cache_key(request))
      :ets.insert(table, {{:refused, build_cache_key(request)}})
      :ok
    else
      call_fallback(wardrik.broker.fallback, :refused, request)
    end
  end

  @doc """
  Takes a signed request from the broker: `granted` carries on the calls waiting on the
  credential, `revoked` forgets its tokens and closes MCP connections that use it.
  """
  @spec deliver(Wardrik.t(), Webhook.request(), DateTime.t()) ::
          :ok | {:error, :not_found | String.t()}
  def deliver(%Wardrik{broker: nil}, _request, _now), do: {:error, :not_found}

  def deliver(%Wardrik{} = wardrik, request, now) do
    with {:ok, secret} <- fetch_secret(wardrik),
         :ok <- Webhook.verify(request, verify: :standard, secret: secret, now: now),
         {:ok, change} <- decode_change(request.body) do
      apply_change(wardrik, change)
    end
  end

  defp decode_change(body) do
    case JSON.decode(body) do
      {:ok, %{"type" => type, "credential" => name, "principal" => id}}
      when type in ["granted", "revoked"] and is_binary(name) and is_binary(id) ->
        {:ok, {type, name, %Principal{id: id}}}

      _other ->
        {:error, "its body isn't a granted or revoked change"}
    end
  end

  defp apply_change(wardrik, {"granted", name, principal}) do
    forget_tokens(wardrik, name, principal)
    forget_waiting(wardrik, name, principal)
    Wardrik.SignIns.resume_waiting(name, principal, Wardrik.agents(wardrik))
  end

  defp apply_change(wardrik, {"revoked", name, principal}) do
    forget_tokens(wardrik, name, principal)
    mcp = Wardrik.mcp(wardrik)
    Wardrik.MCP.disconnect(mcp, credential: name, principal: principal.id)
  end

  defp forget_tokens(wardrik, name, %Principal{id: id}) do
    table = build_table_name(wardrik.name)
    :ets.match_delete(table, {{name, id, :_}, :_, :_})
  end

  defp forget_waiting(wardrik, name, %Principal{id: id}) do
    table = build_table_name(wardrik.name)
    :ets.match_delete(table, {{:waiting, name, id, :_}, :_, :_})
  end

  defp ask_waiting(instance) do
    case Wardrik.Instance.fetch(instance) do
      {:ok, wardrik} -> ask_each_waiting(wardrik)
      :error -> :ok
    end
  end

  defp ask_each_waiting(wardrik) do
    table = build_table_name(wardrik.name)
    now = System.monotonic_time(:second)

    table
    |> :ets.match_object({{:waiting, :_, :_, :_}, :_, :_})
    |> Enum.each(&ask_once_more(&1, wardrik, table, now))
  end

  defp ask_once_more({key, _call, until}, _wardrik, table, now) when until <= now,
    do: :ets.delete(table, key)

  defp ask_once_more({{:waiting, name, id, agent} = key, call, _until}, wardrik, table, now) do
    principal = %Principal{id: id}
    request = %Request{name: name, principal: principal, agent: agent, call: call}

    case ask_broker(request, wardrik, table, now) do
      {:authorize, _url} ->
        :ok

      _answered ->
        :ets.delete(table, key)
        Wardrik.SignIns.resume_waiting(name, principal, Wardrik.agents(wardrik))
    end
  end

  defp fetch_from_broker(%Request{principal: nil}, _wardrik), do: {:error, :no_principal}

  defp fetch_from_broker(request, wardrik) do
    table = build_table_name(wardrik.name)
    key = build_cache_key(request)
    now = System.monotonic_time(:second)

    case :ets.lookup(table, key) do
      [{^key, token, expires}] when expires > now -> {:ok, token}
      _missing -> ask_broker(request, wardrik, table, now)
    end
  end

  defp ask_broker(request, wardrik, table, now) do
    refused = :ets.take(table, {:refused, build_cache_key(request)}) != []

    body =
      JSON.encode!(%{
        type: "credential",
        credential: request.name,
        principal: request.principal.id,
        agent: request.agent,
        call: request.call,
        refused: refused
      })

    with {:ok, secret} <- fetch_secret(wardrik),
         {:ok, answer} <- post_to_broker(wardrik.broker, secret, body) do
      handle_answer(answer, request, wardrik, now)
    end
  end

  defp handle_answer(%{"authorize" => url}, request, wardrik, now) when is_binary(url) do
    keep_waiting(request, wardrik, now)
    {:authorize, url}
  end

  defp handle_answer(%{"error" => message}, _request, _wardrik, _now) when is_binary(message),
    do: {:error, message}

  defp handle_answer(answer, request, wardrik, now) do
    table = build_table_name(wardrik.name)

    case build_credential(answer) do
      {:ok, credential} ->
        cache_credential(table, build_cache_key(request), credential, answer["expires_in"], now)
        {:ok, credential}

      :error ->
        {:error, "The credential broker's answer has no token, url, authorize or error."}
    end
  end

  defp keep_waiting(%Request{principal: %Principal{id: id}} = request, wardrik, now) do
    table = build_table_name(wardrik.name)
    key = {:waiting, request.name, id, request.agent}
    until = now + count_wait_seconds(wardrik.approval_timeout)
    :ets.insert_new(table, {key, request.call, until})
  end

  defp count_wait_seconds(:infinity), do: @longest_wait
  defp count_wait_seconds(seconds), do: seconds

  defp build_credential(answer) do
    endpoint = %Endpoint{
      token: answer["token"],
      url: answer["url"],
      headers: Map.get(answer, "headers", %{})
    }

    if valid_endpoint?(endpoint), do: {:ok, reduce_to_token(endpoint)}, else: :error
  end

  defp valid_endpoint?(%Endpoint{token: token, url: url, headers: headers}) do
    text_or_nil?(token) and text_or_nil?(url) and is_map(headers) and
      Enum.all?(headers, fn {_name, value} -> is_binary(value) end) and
      {token, url, headers} != {nil, nil, %{}}
  end

  defp text_or_nil?(value), do: is_nil(value) or is_binary(value)

  defp reduce_to_token(%Endpoint{token: token, url: nil, headers: headers})
       when map_size(headers) == 0,
       do: token

  defp reduce_to_token(endpoint), do: endpoint

  defp cache_credential(table, key, credential, seconds, now)
       when is_integer(seconds) and seconds > 0,
       do: :ets.insert(table, {key, credential, now + seconds})

  defp cache_credential(_table, _key, _credential, _seconds, _now), do: :ok

  defp post_to_broker(settings, secret, body) do
    options =
      Keyword.merge(
        [
          body: body,
          headers: [{"content-type", "application/json"} | Webhook.sign(secret, body)],
          retry: :transient,
          receive_timeout: 10_000
        ],
        settings.req_options
      )

    case Req.post(settings.url, options) do
      {:ok, %Req.Response{status: 200, body: %{} = answer}} ->
        {:ok, answer}

      {:ok, %Req.Response{status: status}} ->
        {:error, "The credential broker answered #{status}."}

      {:error, exception} ->
        {:error, "The credential broker can't be reached: #{Exception.message(exception)}"}
    end
  end

  defp read_servers(%{"servers" => listed} = answer) when is_map(listed) do
    servers =
      for {name, %{"credential" => credential} = entry} <- listed,
          is_binary(name) and is_binary(credential),
          do: read_server(name, credential, entry)

    seconds = read_seconds(answer["expires_in"])
    {:ok, %{servers: servers, expires_in: seconds}}
  end

  defp read_servers(%{"error" => message}) when is_binary(message), do: {:error, message}

  defp read_servers(_answer), do: {:error, "The credential broker lists no servers."}

  defp read_server(name, credential, entry) do
    %Server{
      name: name,
      credential: credential,
      url: read_text(entry["url"]),
      trusted: entry["trusted"] == true
    }
  end

  defp read_text(text) when is_binary(text), do: text
  defp read_text(_other), do: nil

  defp read_seconds(seconds) when is_integer(seconds) and seconds >= 30, do: seconds
  defp read_seconds(_other), do: 300

  defp fetch_secret(%Wardrik{broker: %{secret: secret}} = wardrik) do
    case Wardrik.Vault.Lookup.resolve_secrets(wardrik, "broker", secret: secret) do
      [secret: value] when is_binary(value) -> {:ok, value}
      [secret: nil] -> {:error, "The deployment hasn't sealed the credential broker's secret."}
    end
  end

  defp call_fallback(nil, :resolve, %Request{name: name}),
    do: {:error, "No credentials to give #{name}."}

  defp call_fallback(nil, :refused, _request), do: :ok

  defp call_fallback(entry, callback, request) do
    {module, opts} = Wardrik.Context.entry(entry)

    cond do
      callback == :resolve ->
        module.resolve(request, opts)

      Code.ensure_loaded?(module) and function_exported?(module, :report_refusal, 2) ->
        module.report_refusal(request, opts)

      true ->
        :ok
    end
  end

  defp build_cache_key(%Request{name: name, principal: %Principal{id: id}, agent: agent}),
    do: {name, id, agent}

  defp build_table_name(name), do: Module.concat(name, Broker)
end
