defmodule Wardrik.Operations.Servers do
  @moduledoc false

  # The MCP servers owners keep for agents. Each runs in `Wardrik.MCP` under its reference, such as
  # `acme:crm`, on every node. The deployment's are those Wardrik starts with, under their names.
  #
  #   * Agents sign in with nothing, a secret sealed for `header` (read as each connection
  #     starts), a credential the deployment's broker answers, an OAuth app the owner may use, or
  #     the server's own app, named `server:` and its name, kept and forgotten with it.
  #   * Your resolver gives each agent its servers. Using another owner's is `mcp_server.use`.
  #   * `Wardrik.MCP` keeps what each node runs the server with. Its record here keeps what it
  #     was added with, and the credential it signs in with.

  @behaviour Wardrik.Owned
  @behaviour Wardrik.Format

  alias Wardrik.Authorizer
  alias Wardrik.Credentials.Broker
  alias Wardrik.Error
  alias Wardrik.OAuth.Apps
  alias Wardrik.Operations.Changes
  alias Wardrik.Owned
  alias Wardrik.Principal
  alias Wardrik.Reason
  alias Wardrik.Scope

  @use {"mcp_server.use", :mcp_server}
  @fields ~w(owner name url auth provider credential settings)a
  @untrusted "You may not mark an MCP server as trusted. Save it without trusted, or ask someone who may."
  @settings ~w(url auth only except trusted timeout max_result_bytes gated cost)

  @impl Wardrik.Owned
  def kind, do: "servers"

  @impl Wardrik.Format
  def version, do: 2

  @impl Wardrik.Format
  def dump(record), do: Map.new(@fields, &{Atom.to_string(&1), Map.fetch!(record, &1)})

  @doc """
  Restores a record, as version `vsn` saved it. Version 1 kept no `settings`, so they hold what
  it did keep: the URL, and the sign-in where the record names it in full.
  """
  @impl Wardrik.Format
  def load(1, record), do: load(2, Map.put(record, "settings", recover_settings(record)))

  def load(2, record), do: {:ok, Map.new(@fields, &{&1, Map.fetch!(record, Atom.to_string(&1))})}

  @doc "Lists the owner's servers. The deployment's include those Wardrik starts with."
  @spec list(Scope.t(), map()) :: {:ok, map()}
  def list(%Scope{wardrik: wardrik}, %{"owner" => owner}) do
    declared = if owner == Owned.deployment(), do: declare(wardrik), else: []
    kept = for record <- Owned.own(wardrik, __MODULE__, owner), do: handle_list(record)
    {:ok, %{"servers" => declared ++ kept}}
  end

  @doc """
  Adds the server `input` describes for the owner, or replaces the owner's server with the same
  name, and starts it on every node. Answers whether agents can call it now, or where the owner
  signs in first.

  People stay signed in to a replaced server while it signs in the same way. A replaced server
  that signed in with its own OAuth app, and now signs in another way, forgets that app and the
  accounts connected with it.

  A server saved with `trusted` set to `true` also needs `mcp_server.trust` on its owner.
  """
  @spec put(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def put(%Scope{wardrik: wardrik} = scope, %{"owner" => owner, "name" => name} = input) do
    key = Owned.reference(owner, name)
    replaced = Owned.get(wardrik, __MODULE__, key)

    with :ok <- authorize_trust(scope, input),
         :ok <- check_undeclared(wardrik, owner, name),
         :ok <- reachable(wardrik, input["url"]),
         {:ok, reached, auth} <- signs_in(wardrik, owner, input),
         opts = options(owner, input, reached),
         :ok <- start(wardrik, key, opts),
         :ok <- Owned.put(wardrik, __MODULE__, record(owner, input, auth, opts)),
         :ok <- forget_replaced(wardrik, replaced, opts[:credential_name]) do
      :ok = :erpc.multicast(Node.list(), Wardrik.MCP, :put, [Wardrik.mcp(wardrik), key, opts])
      change(scope, "server.added", {owner, name, describe(input)})
      answer(wardrik, owner, {auth, opts[:credential_name]}, name)
    end
  end

  @doc "Removes one of the owner's servers and the sign-ins to it, and stops it on every node."
  @spec remove(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def remove(%Scope{wardrik: wardrik} = scope, %{"owner" => owner, "name" => name}) do
    key = Owned.reference(owner, name)

    case Owned.get(wardrik, __MODULE__, key) do
      nil ->
        not_removed(wardrik, owner, name)

      record ->
        mcp = Wardrik.mcp(wardrik)
        _stopped = Wardrik.MCP.remove(mcp, key)
        :ok = :erpc.multicast(Node.list(), Wardrik.MCP, :remove, [mcp, key])
        forget_sign_ins(wardrik, record)
        :ok = Owned.delete(wardrik, __MODULE__, owner, name)
        change(scope, "server.removed", {owner, name, %{}})
        {:ok, handle_list(record)}
    end
  end

  @doc "Returns who keeps the server Wardrik runs as `key`, or `nil` if there's none."
  @spec owner(Wardrik.t(), String.t()) :: String.t() | nil
  def owner(wardrik, key) do
    cond do
      declared?(wardrik, key) -> Owned.deployment()
      record = Owned.get(wardrik, __MODULE__, key) -> record.owner
      true -> nil
    end
  end

  @doc """
  Returns the servers `principal`'s agents reach, by name, as `Wardrik.Resolved`'s `:servers`
  takes them: its own of each name, else the one another owner lets it use, else the
  deployment's. A name more than one other owner's would do for is left out.
  """
  @spec list_reached(Wardrik.t(), Principal.t()) :: %{String.t() => String.t()}
  def list_reached(wardrik, principal) do
    candidates =
      for(
        record <- Owned.all(wardrik, __MODULE__),
        do: %{
          owner: record.owner,
          name: record.name,
          key: Owned.reference(record.owner, record.name)
        }
      ) ++
        for(
          {name, _opts} <- wardrik.mcp,
          name = to_string(name),
          do: %{owner: Owned.deployment(), name: name, key: name}
        )

    for {name, named} <- Enum.group_by(candidates, & &1.name),
        %{key: key} <- [Owned.choose(wardrik, principal, named, @use)],
        into: %{},
        do: {name, key}
  end

  defp declare(wardrik) do
    for {name, opts} <- wardrik.mcp do
      server = %{
        "owner" => Owned.deployment(),
        "name" => to_string(name),
        "source" => "config",
        "auth" => declare_auth(wardrik, opts)
      }

      put(server, "url", url(opts[:transport]))
    end
  end

  defp url({:streamable_http, http}), do: http[:url]
  defp url(_stdio), do: nil

  defp declare_auth(wardrik, opts) do
    credential = opts[:credential_name]

    cond do
      credential != nil and Broker.answers?(wardrik, credential) -> "broker"
      credential != nil -> "oauth"
      headers?(opts[:transport]) -> "secret"
      true -> "none"
    end
  end

  defp headers?({:streamable_http, http}), do: Enum.any?(http[:headers] || %{})
  defp headers?(_stdio), do: false

  defp authorize_trust(scope, %{"trusted" => true, "owner" => owner}) do
    case Authorizer.authorize(scope, action: "mcp_server.trust", resource: {:mcp_server, owner}) do
      :ok -> :ok
      {:error, _reason} -> {:error, Error.new(:forbidden, @untrusted)}
    end
  end

  defp authorize_trust(_scope, _input), do: :ok

  defp check_undeclared(wardrik, owner, name) do
    if owner == Owned.deployment() and declared?(wardrik, name),
      do:
        {:error,
         Error.new(
           :conflict,
           "#{name} is an MCP server that the deployment's configuration declares."
         )},
      else: :ok
  end

  defp not_removed(wardrik, owner, name) do
    if owner == Owned.deployment() and declared?(wardrik, name),
      do:
        {:error,
         Error.new(
           :invalid_request,
           "#{name} is an MCP server that the deployment's configuration declares."
         )},
      else: {:error, Error.new(:not_found, "#{owner} has no server #{name}.")}
  end

  defp declared?(wardrik, name), do: Enum.any?(wardrik.mcp, &(to_string(elem(&1, 0)) == name))

  defp reachable(wardrik, url) do
    case wardrik.egress.(url) do
      :ok ->
        :ok

      {:error, why} ->
        {:error, Error.new(:invalid_request, "The server can't be reached: #{why}.")}
    end
  end

  defp signs_in(_wardrik, _owner, %{"auth" => %{"none" => _none}}), do: {:ok, [], "none"}

  # The header names the secret, read as each connection starts, so a new value takes effect.
  defp signs_in(wardrik, owner, %{"auth" => %{"secret" => %{"name" => name} = secret}}) do
    vault = Wardrik.vault(wardrik)

    if {owner, name, :header} in Wardrik.Vault.list(vault) do
      sent = build_secret_header(Map.get(secret, "scheme", "Bearer"), name)
      {:ok, [headers: %{Map.get(secret, "header", "authorization") => sent}], "secret"}
    else
      {:error,
       Error.new(:invalid_request, "#{owner} holds no secret #{name} sealed as a header.")}
    end
  end

  defp signs_in(wardrik, _owner, %{"auth" => %{"broker" => %{"credential" => credential}}}) do
    if Broker.answers?(wardrik, credential) do
      {:ok, [credential_name: credential], "broker"}
    else
      {:error,
       Error.new(:invalid_request, "The deployment has no broker that answers #{credential}.")}
    end
  end

  defp signs_in(%Wardrik{oauth: nil}, _owner, %{"auth" => %{"oauth" => _oauth}}),
    do:
      {:error,
       Error.new(
         :not_supported,
         "This deployment can't sign in to servers, because OAuth isn't set up."
       )}

  # A server naming an OAuth app signs in with the one its owner would. Connecting that app once
  # covers the server.
  defp signs_in(wardrik, owner, %{"auth" => %{"oauth" => %{"provider" => provider}}}) do
    case Apps.choose(wardrik, %Principal{id: owner}, provider) do
      %{} = app -> {:ok, [credential_name: Apps.reference(app)], "oauth"}
      _none -> {:error, Error.new(:invalid_request, "#{owner} has no OAuth app #{provider}.")}
    end
  end

  # Its own sign-in is an OAuth app named for it, which only it uses.
  defp signs_in(wardrik, owner, %{"auth" => %{"oauth" => oauth}} = input) do
    app = Map.merge(oauth, %{"name" => "server:" <> input["name"], "resource" => input["url"]})

    case Apps.keep(wardrik, owner, app) do
      {:ok, kept} ->
        {:ok, [credential_name: Apps.reference(kept)], "oauth"}

      {:error, %Error{message: why}} ->
        {:error, Error.new(:invalid_request, "#{input["name"]} can't be signed in with: #{why}")}
    end
  end

  defp build_secret_header("", name), do: {:secret, name}
  defp build_secret_header(scheme, name), do: [scheme <> " ", {:secret, name}]

  defp options(owner, %{"name" => name, "url" => url} = input, reached) do
    {headers, reached} = Keyword.pop(reached, :headers)
    http = if headers, do: [url: url, headers: headers], else: [url: url]

    narrowed =
      for {key, value} <- [
            only: input["only"],
            except: input["except"],
            trusted: input["trusted"],
            timeout: convert_timeout(input["timeout"]),
            max_result_bytes: input["max_result_bytes"],
            gated: input["gated"],
            cost: convert_cost(input["cost"])
          ],
          value != nil,
          do: {key, value}

    [transport: {:streamable_http, http}, prefix: name, owner: owner] ++ narrowed ++ reached
  end

  defp convert_timeout(nil), do: nil
  defp convert_timeout(seconds), do: :timer.seconds(seconds)

  defp convert_cost(nil), do: nil
  defp convert_cost(%{"usd" => usd}), do: [usd: usd]

  defp start(wardrik, key, opts) do
    mcp = Wardrik.mcp(wardrik)

    case Wardrik.MCP.put(mcp, key, opts) do
      :ok -> :ok
      {:error, why} -> {:error, Error.new(:invalid_request, "The server doesn't read: #{why}")}
    end
  end

  defp record(owner, input, auth, opts) do
    %{
      owner: owner,
      name: input["name"],
      url: input["url"],
      auth: auth,
      provider: get_in(input, ["auth", "oauth", "provider"]),
      credential: opts[:credential_name],
      settings: Map.take(input, @settings)
    }
  end

  defp describe(%{"trusted" => true, "url" => url}), do: %{"url" => url, "trusted" => true}
  defp describe(%{"url" => url}), do: %{"url" => url}

  defp recover_settings(%{"url" => url} = record),
    do: put(%{"url" => url}, "auth", recover_auth(record))

  defp recover_auth(%{"auth" => "none"}), do: %{"none" => %{}}

  defp recover_auth(%{"auth" => "oauth", "provider" => provider}) when is_binary(provider),
    do: %{"oauth" => %{"provider" => provider}}

  defp recover_auth(_record), do: nil

  defp handle_list(record) do
    %{
      "owner" => record.owner,
      "name" => record.name,
      "source" => "runtime",
      "url" => record.url,
      "auth" => record.auth,
      "settings" => record.settings
    }
  end

  defp answer(wardrik, owner, {"oauth", credential}, name) do
    if credential in hold(wardrik, owner),
      do: {:ok, %{"server" => name, "connected" => true}},
      else: authorizing(wardrik, {owner, credential}, name)
  end

  defp answer(_wardrik, _owner, _auth, name),
    do: {:ok, %{"server" => name, "connected" => true}}

  defp hold(wardrik, owner) do
    wardrik
    |> Wardrik.vault()
    |> Wardrik.Vault.names(%Principal{id: owner})
  end

  defp authorizing(wardrik, {owner, credential}, name) do
    case Wardrik.sign_in(wardrik, credential, %Principal{id: owner}) do
      {:ok, started} ->
        authorization = Map.new(started, fn {key, value} -> {Atom.to_string(key), value} end)
        {:ok, %{"server" => name, "connected" => false, "authorization" => authorization}}

      {:error, reason} ->
        {:error,
         Error.new(:unavailable, "#{name} can't be signed in to now: #{Reason.message(reason)}")}
    end
  end

  # A server that names an OAuth app leaves the app, and the accounts connected with it, alone.
  defp forget_sign_ins(wardrik, %{auth: "oauth", provider: nil, credential: credential} = record) do
    vault = Wardrik.vault(wardrik)

    for {id, ^credential, _kind} <- Wardrik.Vault.list(vault),
        do: Wardrik.Vault.delete(vault, %Principal{id: id}, credential)

    _forgotten = Apps.forget(wardrik, record.owner, "server:" <> record.name)
    :ok
  end

  defp forget_sign_ins(_wardrik, _record), do: :ok

  defp forget_replaced(wardrik, %{credential: credential} = replaced, kept)
       when credential != kept,
       do: forget_sign_ins(wardrik, replaced)

  defp forget_replaced(_wardrik, _replaced, _kept), do: :ok

  defp change(scope, type, {owner, name, data}),
    do:
      Changes.record_deployment(scope,
        type: type,
        subject: "servers/" <> name,
        data: %{"server" => Map.put(data, "name", name), "owner" => owner}
      )

  defp put(map, _key, nil), do: map
  defp put(map, key, value), do: Map.put(map, key, value)
end
