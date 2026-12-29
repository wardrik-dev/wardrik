defmodule Wardrik.OAuth do
  @moduledoc """
  Lets a user connect their account at another service, such as GitHub, so that an agent's tools can
  act in that account.

  It's the "Connect GitHub" button that many web apps have. The user signs in at the service and agrees,
  and the service gives your app a token. Wardrik runs that sign-in, keeps the token in the
  `Wardrik.Vault`, and refreshes the token when it expires. If a tool needs an account that the user
  hasn't connected, the call waits until the user signs in.

  Set Wardrik's `:oauth` option. It needs `:vault_keys` too:

      oauth: [page: "https://agents.example.com/oauth", resolver: {MyApp.OAuthApps, []}]

  `page` is the address where services send users back to. `Wardrik.OAuth.Plug` serves it. The
  `Wardrik.OAuth.Resolver` returns your registration with the service, such as its client ID and secret.
  [Credentials](credentials.md) sets up both.

  ## Notes

    * Mount `Wardrik.OAuth.Plug` at `page` to finish sign-ins.
    * `:resolver` gives the OAuth app each user signs in with. See `Wardrik.OAuth.Resolver`.
    * A token is refreshed only by the OAuth app that issued it.

  ## With WardrikCore alone

  `Wardrik` does this for you. Do it yourself only to use this part with `WardrikCore` and without
  `Wardrik`:

      children = [
        {Wardrik.Vault, name: MyApp.Vault, store: store, keys: keys, grants: {Wardrik.OAuth, MyApp.OAuth}},
        {Wardrik.OAuth,
         name: MyApp.OAuth,
         vault: MyApp.Vault,
         store: store,
         page: "https://agents.example.com/oauth",
         resolver: {MyApp.OAuthApps, []},
         on_granted: {MyApp.Agents, :granted, []}}
      ]
  """

  @behaviour Wardrik.Vault.Grants

  use Supervisor

  alias Wardrik.OAuth.Flow
  alias Wardrik.OAuth.Provider
  alias Wardrik.OAuth.Registration
  alias Wardrik.OAuth.Renewal
  alias Wardrik.OAuth.Resolver
  alias Wardrik.OAuth.Token
  alias Wardrik.Principal
  alias Wardrik.Vault.Grants
  alias Wardrik.Vault.Secret

  @schema NimbleOptions.new!(
            name: [type: :atom, required: true, doc: "The name functions reach it by."],
            vault: [type: :any, required: true, doc: "The `Wardrik.Vault` grants are sealed in."],
            store: [
              type: :any,
              required: true,
              doc: "The `Wardrik.Store` for the clients Wardrik registers."
            ],
            page: [
              type: :string,
              required: true,
              doc: """
              The URL `Wardrik.OAuth.Plug` is mounted at, such as `"https://agents.example.com/oauth"`.
              """
            ],
            resolver: [
              type: :mod_arg,
              required: true,
              doc: """
              `{module, config}`, the `Wardrik.OAuth.Resolver` that gives each user's providers.
              """
            ],
            on_granted: [
              type: {:or, [:mfa, nil]},
              default: nil,
              doc: """
              `{module, function, args}` called with the provider's name and the principal, then
              `args`, after each sign-in.
              """
            ],
            client_name: [
              type: :string,
              doc:
                "The name that a service shows for each client that the deployment registers. " <>
                  "Unless set, it's the host of `:page`, such as `agents.example.com`."
            ],
            req_options: [
              type: :keyword_list,
              default: [],
              doc: "Extra options for every `Req` request."
            ],
            check: [
              type: {:or, [{:fun, 1}, nil]},
              default: nil,
              doc: """
              Called on each URL before a request, returning `:ok` or `{:error, reason}`. Use one
              when users add providers by URL. Without it, any `https` URL, and `http` on
              localhost, is reached.
              """
            ]
          )

  @doc """
  Starts `Wardrik.OAuth`.

  ## Options

  #{NimbleOptions.docs(@schema)}
  """
  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts) do
    opts = NimbleOptions.validate!(opts, @schema)
    Supervisor.start_link(__MODULE__, Map.new(opts), name: Keyword.fetch!(opts, :name))
  end

  @doc "Returns the Client ID Metadata Document served at `{page}/client`."
  @spec client_document(atom()) :: map()
  def client_document(oauth) do
    oauth
    |> settings()
    |> Registration.document()
  end

  @doc """
  Forgets the client Wardrik registered for the provider `key`. Call it when you delete that app.

      :ok = Wardrik.OAuth.forget_client(MyApp.OAuth, "linear/app_1")
  """
  @spec forget_client(atom(), String.t()) :: :ok | {:error, term()}
  def forget_client(oauth, key) do
    oauth
    |> settings()
    |> Registration.forget(key)
  end

  @doc """
  Starts `principal`'s sign-in with the provider `name`, or returns the one under way.

      Wardrik.OAuth.authorize(MyApp.OAuth, "github", principal)
      #=> {:ok, %{url: "https://github.com/login/oauth/authorize?..."}}

      Wardrik.OAuth.authorize(MyApp.OAuth, "linear", principal)
      #=> {:ok, %{url: "https://linear.app/device", code: "WDJB-MJHT"}}

  A device sign-in gives the `code` to enter at `url`.
  """
  @spec authorize(atom(), String.t(), Principal.t()) ::
          {:ok, %{required(:url) => String.t(), optional(:code) => String.t()}} | {:error, term()}
  def authorize(oauth, name, principal) do
    settings = settings(oauth)

    with {:ok, provider} <- resolve(settings, name, principal),
         do: Flow.sign_in(settings, provider, principal)
  end

  @doc """
  Describes the device sign-in `id`, for a CLI to show its code.

  Returns `{:ok, map}` with `:provider`, `:principal`, `:user_code` and `:verification_uri`, or
  `:error` if it has ended.
  """
  @spec flow(atom(), String.t()) :: {:ok, map()} | :error
  def flow(oauth, id) do
    registry = registry(oauth)

    case Registry.lookup(registry, {:id, id}) do
      [{pid, _value}] -> describe(pid)
      [] -> :error
    end
  end

  @doc """
  Describes the browser sign-in whose URL carries `state`, for an app to pair the callback with
  whoever started it, such as one an agent started while waiting for a sign-in.

  Returns `{:ok, map}` with `:provider`, `:principal` and `:url`, or `:error` if it has ended.
  """
  @spec fetch_sign_in(atom(), String.t()) :: {:ok, map()} | :error
  def fetch_sign_in(oauth, state) do
    registry = registry(oauth)

    case Registry.lookup(registry, {:state, state}) do
      [{pid, _value}] -> describe(pid)
      [] -> :error
    end
  end

  @doc """
  Returns whether `principal`'s sign-in to the provider `name` is under way.

      Wardrik.OAuth.signing_in?(MyApp.OAuth, "github", principal)
      #=> true

  `false` once it's granted, declined or expired.
  """
  @spec signing_in?(atom(), String.t(), Principal.t()) :: boolean()
  def signing_in?(oauth, name, %Principal{id: id}) do
    registry = registry(oauth)
    Registry.lookup(registry, {:flow, name, id}) != []
  end

  defp describe(pid) do
    {:ok, Flow.describe(pid)}
  catch
    :exit, _ended -> :error
  end

  @doc """
  Finishes a browser sign-in from its callback's query params. `Wardrik.OAuth.Plug` calls it.

      Wardrik.OAuth.finish(MyApp.OAuth, params, as: current_principal)
      #=> {:ok, %{provider: "github", principal: %Wardrik.Principal{id: "user:jon"}}}

  `as:` is who is signed in to your app at the browser.

    * `{:error, :wrong_principal}` - someone else started it. It stays open for them.
    * `{:error, :no_such_flow}` - it has ended.
  """
  @spec finish(atom(), map(), keyword()) ::
          {:ok, %{provider: String.t(), principal: Principal.t()}} | {:error, term()}
  def finish(oauth, params, opts) do
    %Principal{} = principal = Keyword.fetch!(opts, :as)

    with %{"state" => state} when is_binary(state) <- params,
         registry = registry(oauth),
         [{pid, _value}] <- Registry.lookup(registry, {:state, state}) do
      handle_finish(pid, params, principal)
    else
      _none -> {:error, :no_such_flow}
    end
  end

  defp handle_finish(pid, params, principal) do
    Flow.finish(pid, params, principal)
  catch
    :exit, _ended -> {:error, :no_such_flow}
  end

  @impl Wardrik.Vault.Grants
  def ask(%Grants.Request{name: name, principal: principal}, oauth),
    do: begin(settings(oauth), name, principal)

  @impl Wardrik.Vault.Grants
  def renew(%Grants.Request{name: name, principal: principal, grant: %{value: value}}, oauth) do
    settings = settings(oauth)

    case handle_renew(settings, name, principal, value) do
      :ask -> begin(settings, name, principal)
      renewed -> renewed
    end
  end

  @impl Wardrik.Vault.Grants
  def report_refusal(%Grants.Request{name: name, principal: principal}, oauth) do
    oauth
    |> settings()
    |> Renewal.expire(name, principal)
  end

  @doc false
  @spec keep(map(), Provider.t(), Principal.t(), Token.t()) ::
          {:ok, Wardrik.Store.vsn()} | {:error, term()}
  def keep(settings, provider, principal, %Token{} = token) do
    condition = over_current(settings.vault, principal, provider.name)

    value = Token.encode(%{token | provider: provider.key})
    secret = %Secret{principal: principal, name: provider.name, value: value}
    Wardrik.Vault.put(settings.vault, secret, [kind: :grant] ++ condition)
  end

  @impl Supervisor
  def init(opts) do
    vault = Map.fetch!(opts, :vault)
    store = Map.fetch!(opts, :store)
    page = Map.fetch!(opts, :page)

    settings = %{
      vault: vault,
      store: Wardrik.Store.scope(store, "wardrik_oauth"),
      client_name: Map.get_lazy(opts, :client_name, fn -> URI.parse(page).host end),
      page: String.trim_trailing(page, "/"),
      resolver: opts.resolver,
      on_granted: opts.on_granted,
      req_options: check(opts.check) ++ opts.req_options,
      registry: registry(opts.name),
      flows: Module.concat(opts.name, Flows)
    }

    children = [
      {Registry, keys: :unique, name: settings.registry, meta: [settings: settings]},
      {DynamicSupervisor, name: settings.flows}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end

  defp check(nil), do: []
  defp check(check), do: [check: check]

  defp settings(oauth) do
    registry = registry(oauth)
    {:ok, settings} = Registry.meta(registry, :settings)
    settings
  rescue
    ArgumentError ->
      reraise ArgumentError,
              "#{inspect(oauth)} isn't started. Add {Wardrik.OAuth, name: #{inspect(oauth)}, ...} to your supervision tree, ahead of what uses it.",
              __STACKTRACE__
  end

  defp registry(oauth), do: Module.concat(oauth, Registry)

  defp begin(settings, name, principal) do
    with {:ok, provider} <- resolve(settings, name, principal),
         do: Flow.begin(settings, provider, principal)
  end

  # A fresh token is used as it is. An expired one is refreshed only by the provider that issued
  # it, so its refresh token and the provider's client never meet another app's.
  defp handle_renew(settings, name, principal, value) do
    case Token.decode(value) do
      {:ok, token} ->
        if Token.fresh?(token),
          do: {:ok, token.access_token},
          else: refresh(settings, name, principal, token)

      {:error, :unreadable} ->
        :ask
    end
  end

  defp refresh(settings, name, principal, token) do
    case resolve(settings, name, principal) do
      {:ok, %Provider{key: key} = provider} ->
        if key == token.provider,
          do: Renewal.renew(settings, provider: provider, principal: principal, token: token),
          else: :ask

      {:error, :not_found} ->
        :ask

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp resolve(settings, name, principal) do
    with {:ok, provider} <-
           Resolver.resolve(settings, %Resolver.Request{name: name, principal: principal}),
         do: {:ok, Registration.put_registered_client(settings, provider)}
  end

  defp over_current(vault, principal, name) do
    case Wardrik.Vault.lookup(vault, principal, name) do
      {:ok, _kind, _value, vsn} -> [if_vsn: vsn]
      {:error, :not_found} -> [if_vsn: nil]
      _unreadable -> []
    end
  end
end
