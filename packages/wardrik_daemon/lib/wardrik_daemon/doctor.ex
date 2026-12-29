defmodule WardrikDaemon.Doctor do
  @moduledoc """
  Checks what the daemon reads, running or not.

      $ wardrik doctor
      ok    env            /home/me/.config/wardrik/env sets 3 variables
      ok    config         /home/me/.config/wardrik/config.yaml reads
      ok    vault          1 key from /home/me/.local/share/wardrik/vault_key, which seals
      ok    mcp linear     lists 23 tools at mcp.linear.app:443
      ok    mcp github     answers at api.githubcopilot.com:443; each user's account reaches it, so its tools aren't listed here
      FAIL  mcp notes      runs npx, which isn't on this machine's PATH
      ok    worker shop    lists 2 tools at shop.example.com:443: refund_order, lookup_order
      ok    agents         2 agent files and 1 policy read

    * It can't open a running daemon's store, so a `${NAME}` only the vault holds goes unchecked.
    * An MCP server at a URL is asked for its tools, unless each user's account or the vault
      reaches it.
    * A tool worker at a URL is asked for its tools with a signed request. Its secret is in the
      vault, so `wardrik doctor` asks the running daemon to sign it.
    * If `config.yaml` doesn't read, nothing after it is checked.
  """

  alias WardrikDaemon.Client
  alias WardrikDaemon.CLIToken
  alias WardrikDaemon.Config
  alias WardrikDaemon.Config.Access
  alias WardrikDaemon.DeploymentKeys
  alias WardrikDaemon.Dirs
  alias WardrikDaemon.Doctor.Disk
  alias WardrikDaemon.EnvFile
  alias WardrikDaemon.EventWebhook

  @typedoc "One check: whether it passed, what it looked at, and what it found."
  @type check() :: {:ok | :warn | :fail, String.t(), String.t()}

  @connect_timeout 5_000
  @retry_delay 2_000
  @unseen_key "config.yaml gives web_search no key. A key sealed with `wardrik vault put BRAVE_API_KEY --for api_key` works too, and this check can't see the vault"

  @doc """
  Runs every check on the files the environment `env` points at.

  ## Options

    * `:req_options` - merged into each request a channel's check makes.
    * `:held` - the names of the secrets the vault holds. Without it, the checks say they can't
      see the vault.
    * `:saved` - the settings that people saved, which fill in what `config.yaml` leaves out. See
      `WardrikDaemon.SavedConfig`. None unless set.
    * `:vault` - the deployment's secrets, a `t:WardrikDaemon.Config.vault/0`. The checks need it
      for each secret in `:held`.
    * `:wardrik` - the name of the running Wardrik. The agent files are checked against the notify
      targets, MCP servers, channels, computers and APIs that people saved in it, as well as those
      in `config.yaml`. Without it, the checks see only those in `config.yaml`. `wardrik doctor`
      runs the checks without it.
  """
  @spec run(%{String.t() => String.t()}, keyword()) :: [check()]
  def run(env, opts \\ []) do
    dirs = Dirs.new(env)
    env = EnvFile.load(dirs.env_file, env)

    saved = Keyword.get(opts, :saved, %{})

    case Config.read(dirs, env, &skip_check/1, saved) do
      {:ok, config} ->
        [env(dirs), configure(dirs, env, opts) | checks(config, dirs, env, opts)]

      {:error, why} ->
        [env(dirs), {:fail, "config", why}]
    end
  end

  @doc "Prints `checks`, a line each. Returns how many failed."
  @spec print([check()]) :: non_neg_integer()
  def print(checks) do
    checks
    |> lines()
    |> Enum.map(&Owl.Data.untag/1)
    |> Enum.each(&IO.puts/1)

    count_failed(checks)
  end

  @doc "Returns `checks` as lines, each labelled in colour by how it went."
  @spec lines([check()]) :: [Owl.Data.t()]
  def lines(checks) do
    width =
      checks
      |> Enum.map(fn {_status, name, _found} -> String.length(name) end)
      |> Enum.max()

    for {status, name, found} <- checks,
        do: [label(status), "  ", String.pad_trailing(name, width), "  ", found]
  end

  @doc "Returns how many of `checks` failed."
  @spec count_failed([check()]) :: non_neg_integer()
  def count_failed(checks), do: Enum.count(checks, &match?({:fail, _name, _found}, &1))

  defp label(:ok), do: Owl.Data.tag("ok  ", :green)
  defp label(:warn), do: Owl.Data.tag("warn", :yellow)
  defp label(:fail), do: Owl.Data.tag("FAIL", :red)

  defp skip_check(name), do: {:ok, "${#{name}}"}

  @doc "Returns `count` of `thing`, such as `1 key` or `2 keys`."
  @spec pluralize(non_neg_integer(), String.t()) :: String.t()
  def pluralize(1, thing), do: "1 #{thing}"
  def pluralize(count, "policy"), do: "#{count} policies"
  def pluralize(count, thing), do: "#{count} #{thing}s"

  defp checks(config, dirs, env, opts) do
    req_options = req_options(opts)
    instance = Keyword.get(opts, :wardrik, WardrikDaemon.Doctor)

    [storage(config, dirs), vault(config, dirs, env), search(config, opts)] ++
      check_broker(config.wardrik[:broker]) ++
      Enum.map(config.mcp, &WardrikDaemon.Doctor.MCP.check(&1, req_options)) ++
      WardrikDaemon.Doctor.Workers.check(config.workers, dirs, opts) ++
      Enum.map(config.harnesses, &harness/1) ++
      Enum.map(config.checkouts, &checkout/1) ++
      computers(config.computers, opts) ++
      media(config.computers.storage, opts) ++
      events(config.events, opts) ++
      Enum.map(config.channels, &channel(&1, req_options)) ++
      Enum.flat_map(config.channels, &check_members(&1, config.access)) ++
      oauth(config, req_options) ++
      Enum.map(config.warnings, &{:warn, "config", &1}) ++
      WardrikDaemon.Doctor.Agents.check(config, dirs, instance) ++
      save(dirs, req_options)
  end

  defp computers(
         %Config.Computers{adapter: {WardrikComputer.Kubernetes, _kubernetes} = adapter},
         _opts
       ),
       do: check_adapter(adapter, "kubernetes", "computer", "")

  defp computers(%Config.Computers{adapter: {adapter, sprites}, templates: templates}, opts) do
    declared = List.delete(templates, Config.Computers.build_linux(adapter))
    held? = "SPRITES_TOKEN" in Keyword.get(opts, :held, [])
    adapter = {adapter, [req_options: req_options(opts)] ++ sprites}

    if Keyword.has_key?(sprites, :token),
      do: check_adapter(adapter, "sprites", "Sprite", "refuses sprites.token: "),
      else: check_saved_token(declared, held?)
  end

  defp check_saved_token(_templates, true), do: [{:ok, "sprites", "computers have a token"}]
  defp check_saved_token([], false), do: []

  defp check_saved_token(_templates, false),
    do: [
      {:warn, "sprites",
       "config.yaml gives computers no token, so agents need the deployment's secret SPRITES_TOKEN " <>
         "to use them. Seal it with `wardrik vault put SPRITES_TOKEN --for api_key`"}
    ]

  defp check_adapter({adapter, opts}, check, thing, refusal) do
    case adapter.list(opts) do
      {:ok, entries} ->
        [{:ok, check, "answers, with #{pluralize(length(entries), thing)}"}]

      {:error, why} ->
        [{:fail, check, refusal <> why}]
    end
  rescue
    error in WardrikComputer.Unavailable -> [{:fail, check, Exception.message(error)}]
  end

  defp events(nil, _opts), do: []

  defp events(events, opts) do
    secret = EventWebhook.secret()

    cond do
      Keyword.has_key?(events, :secret) -> []
      secret in Keyword.get(opts, :held, []) -> [{:ok, "events", "are signed with #{secret}"}]
      true -> [{:warn, "events", describe_missing_secret(secret)}]
    end
  end

  defp describe_missing_secret(secret),
    do:
      "events gives no secret, so they aren't posted until the deployment holds #{secret}. " <>
        "Seal it with `wardrik vault put #{secret} --for signing_secret`"

  defp media(nil, _opts), do: []

  defp media({storage, media}, opts) do
    held = Keyword.get(opts, :held, [])

    case Config.Media.list_secrets({storage, media}) -- held do
      [] -> check_storage(storage, [req_options: req_options(opts)] ++ build_keys(opts) ++ media)
      missing -> [{:warn, "media", describe_missing(missing)}]
    end
  end

  defp build_keys(opts) do
    case Keyword.fetch(opts, :vault) do
      {:ok, vault} -> DeploymentKeys.build_options(vault)
      :error -> []
    end
  end

  defp check_storage(storage, media) do
    case storage.check(media) do
      {:ok, found} -> [{:ok, "media", found}]
      {:error, why} -> [{:fail, "media", why}]
    end
  end

  defp describe_missing(names) do
    commands = Enum.map_join(names, " and ", &"`wardrik vault put #{&1} --for api_key`")

    "media has no keys, so agents need the deployment's secrets to share files. " <>
      "Seal them with #{commands}"
  end

  defp req_options(opts), do: Keyword.get(opts, :req_options, [])

  # Saved states are the running daemon's to read; with none running, the other checks say so.
  defp save(dirs, req_options) do
    path = Dirs.data_home(dirs, "cli_token")

    with {:ok, %{url: url, secret: secret}} <- CLIToken.read(path),
         {:ok, agents} <- list(%Client{url: url, secret: secret, req_options: req_options}, %{}) do
      agents
      |> Enum.filter(&(&1["status"] == "unreadable"))
      |> unreadable_checks()
    else
      _unreached -> []
    end
  end

  defp unreadable_checks([]), do: [{:ok, "saved", "every agent's saved state reads"}]
  defp unreadable_checks(agents), do: Enum.map(agents, &unreadable/1)

  defp list(client, input) do
    with {:ok, %{"agents" => agents} = page} <- Client.run(client, "agents.list", input),
         do: more(client, agents, page["next"])
  end

  defp more(_client, agents, nil), do: {:ok, agents}

  defp more(client, agents, next) do
    with {:ok, rest} <- list(client, %{"after" => next}), do: {:ok, agents ++ rest}
  end

  defp unreadable(%{"problem" => problem} = agent) do
    {:fail, "saved",
     "#{name_agent(agent)} can't start because its saved state can't be read: #{problem}. Define the agent again to start it over. For an agent in agents/, run `wardrik reload`."}
  end

  defp name_agent(%{"display_name" => name, "id" => id}), do: "#{name} (#{id})"
  defp name_agent(%{"id" => id}), do: id

  defp env(%Dirs{env_file: path}) do
    case File.stat(path) do
      {:error, :enoent} ->
        {:ok, "env", "#{path} isn't there, so nothing is set from it"}

      {:ok, %File.Stat{mode: mode}} when Bitwise.band(mode, 0o077) != 0 ->
        {:fail, "env", "#{path} can be read by others; chmod 600 it"}

      {:ok, _stat} ->
        env_lines(path)
    end
  end

  defp env_lines(path) do
    case EnvFile.unread(path) do
      [] -> {:ok, "env", "#{path} sets #{map_size(EnvFile.load(path, %{}))} variables"}
      lines -> {:fail, "env", "#{path} sets no variable on line #{Enum.join(lines, ", ")}"}
    end
  end

  defp configure(dirs, env, opts) do
    path = Dirs.config(dirs, "config.yaml")

    sealable = Config.sealable(dirs)
    held = Keyword.get(opts, :held, [])

    case Enum.reject(sealable, &(Map.has_key?(env, &1) or &1 in held)) do
      [] ->
        {:ok, "config", "#{path} reads"}

      names ->
        {:ok, "config",
         "#{path} reads; the vault must hold #{Enum.join(names, ", ")}. `wardrik vault setup --check` says which it lacks"}
    end
  end

  defp vault(config, dirs, env) do
    case keys(config, dirs, env) do
      nil ->
        {:ok, "vault",
         "no key yet; the daemon makes #{Dirs.data_home(dirs, "vault_key")} as it starts"}

      {from, keys} ->
        sealing(from, keys)
    end
  end

  defp keys(%Config{keys: [_ | _] = keys}, _dirs, _env), do: {"config.yaml", keys}
  defp keys(_config, _dirs, %{"WARDRIK_VAULT_KEY" => key}), do: {"WARDRIK_VAULT_KEY", [key]}

  defp keys(_config, dirs, _env) do
    path = Dirs.data_home(dirs, "vault_key")

    case File.read(path) do
      {:ok, key} -> {path, [String.trim(key)]}
      {:error, _reason} -> nil
    end
  end

  defp sealing(from, keys) do
    if length(Wardrik.Vault.Sealed.decode_keys(keys)) == length(keys),
      do: {:ok, "vault", "#{pluralize(length(keys), "key")} from #{from}, which seals"},
      else: {:fail, "vault", "a key from #{from} isn't 32 bytes of base64"}
  end

  defp storage(%Config{storage: nil}, dirs), do: Disk.check(dirs.data)

  defp storage(%Config{storage: {:postgres, url}}, _dirs) do
    %URI{host: host, port: port, path: path} = URI.parse(url)
    where = "#{host}:#{port || 5432}#{path}"

    case reachable(host, port || 5432) do
      :ok -> {:ok, "storage", "keeps everything in Postgres at #{where}"}
      {:error, why} -> {:fail, "storage", "Postgres at #{where} doesn't answer: #{why}"}
    end
  end

  defp storage(%Config{storage: {:s3, opts}}, _dirs) do
    where = "the bucket #{opts[:bucket]} at #{opts[:endpoint]}"
    %URI{host: host, port: port} = URI.parse(opts[:endpoint])

    case reachable(host, port) do
      :ok -> {:ok, "storage", "keeps everything in #{where}"}
      {:error, why} -> {:fail, "storage", "#{where} doesn't answer: #{why}"}
    end
  end

  defp search(%Config{services: %{web_search: service}}, opts) do
    case Keyword.fetch(opts, :held) do
      {:ok, held} ->
        check_service_token(service.bearer_token, service.bearer_token in held)

      :error ->
        {:warn, "web_search",
         "this check can't see whether the vault holds #{service.bearer_token}. The dashboard's Health page can"}
    end
  end

  defp search(config, opts), do: brave(config, opts)

  defp check_service_token(_name, true),
    do: {:ok, "web_search", "web_search has a service and its token"}

  defp check_service_token(name, false),
    do:
      {:warn, "web_search",
       "web_search's service has no token. Seal it with wardrik vault put #{name} --for api_key"}

  defp brave(%Config{brave: nil}, opts) do
    case Keyword.fetch(opts, :held) do
      {:ok, held} -> search_key("BRAVE_API_KEY" in held)
      :error -> {:warn, "brave", @unseen_key}
    end
  end

  defp brave(_config, _opts), do: search_key(true)

  defp search_key(true), do: {:ok, "brave", "web_search has a key"}

  defp search_key(false),
    do: {:warn, "brave", "web_search has no key. Save BRAVE_API_KEY for agents that search"}

  defp check_broker(nil), do: []

  defp check_broker(opts) do
    %URI{host: host, port: port} = URI.parse(opts[:url])
    names = Enum.join(opts[:credentials], ", ")

    case reachable(host, port) do
      :ok -> [{:ok, "broker", "answers #{names} at #{host}:#{port}"}]
      {:error, why} -> [{:fail, "broker", "doesn't answer at #{host}:#{port}: #{why}"}]
    end
  end

  defp harness({name, opts}) do
    command = Keyword.fetch!(opts, :command)

    if System.find_executable(command),
      do: {:ok, "harness #{name}", "runs #{command}"},
      else: {:fail, "harness #{name}", "runs #{command}, which isn't on this machine's PATH"}
  end

  defp checkout({name, opts}) do
    path = Keyword.fetch!(opts, :path)
    base = Keyword.fetch!(opts, :base)

    case System.cmd("git", ["-C", path, "rev-parse", "--verify", base], stderr_to_stdout: true) do
      {_head, 0} ->
        {:ok, "checkout #{name}", "#{path} is a git repository; new work starts from #{base}"}

      {_output, _status} ->
        {:fail, "checkout #{name}", "#{path} isn't a git repository with #{base}"}
    end
  end

  @doc "Returns `:ok` if `host` takes a TCP connection on `port`, or why not."
  @spec reachable(String.t(), :inet.port_number()) :: :ok | {:error, charlist()}
  def reachable(host, port) do
    address = to_charlist(host)

    case :gen_tcp.connect(address, port, [], @connect_timeout) do
      {:ok, socket} -> :gen_tcp.close(socket)
      {:error, reason} -> {:error, :inet.format_error(reason)}
    end
  end

  defp channel({name, {adapter, opts}}, req_options) do
    with {:ok, how} <- adapter.describe(opts),
         {:ok, reached} <- reach(adapter, opts, req_options) do
      {:ok, "channel #{name}", Enum.join([how, reached, members(opts[:identities])], "; ")}
    else
      {:error, why} -> {:fail, "channel #{name}", why}
    end
  end

  defp check_members({name, {_adapter, opts}}, access) do
    {_module, identities} = opts[:identities]

    users =
      identities[:members]
      |> Map.values()
      |> Enum.uniq()
      |> Enum.sort()

    for user <- Access.list_unbound(access, users, groups: identities[:member_groups]) do
      {:warn, "channel #{name}",
       "user:#{user} has no role, so that member reaches only agents that they own. Give the " <>
         "user a role under bindings in config.yaml"}
    end
  end

  defp reach(adapter, opts, req_options) do
    cond do
      Enum.any?([opts[:token], opts[:app_token]], &sealed?/1) ->
        {:ok, "its tokens are checked as the daemon starts, since the vault holds them"}

      Code.ensure_loaded?(adapter) and function_exported?(adapter, :check, 1) ->
        opts
        |> Keyword.put(:req_options, req_options)
        |> adapter.check()

      true ->
        {:ok, "its tokens aren't checked"}
    end
  end

  defp sealed?(value), do: is_binary(value) and String.starts_with?(value, "${")

  defp members({_module, opts}) do
    mapped = "#{pluralize(map_size(opts[:members]), "member")} mapped to users"
    domains = for {domain, org} <- opts[:domains], do: "#{domain} members to #{org}"
    Enum.join([mapped | domains] ++ ["others refused"], ", ")
  end

  defp oauth(%Config{oauth: nil}, _req_options), do: []

  defp oauth(config, req_options) do
    providers = config.oauth[:providers]

    if providers != [] and Enum.all?(providers, fn {_name, opts} -> opts[:flow] == :device end),
      do: [{:ok, "oauth", "signs people in with a device code, which needs no callback"}],
      else: [callback(Config.base_url(config), req_options)]
  end

  defp callback(base_url, req_options) do
    [
      url: base_url <> "/v1/openapi.json",
      retry: :transient,
      max_retries: 1,
      retry_delay: @retry_delay,
      retry_log_level: false,
      receive_timeout: @connect_timeout
    ]
    |> Keyword.merge(req_options)
    |> Req.get()
    |> describe_callback(base_url)
  end

  defp describe_callback(
         {:ok, %Req.Response{status: 200, body: %{"openapi" => _version}}},
         base_url
       ),
       do: {:ok, "oauth", "#{base_url}/oauth reaches the daemon"}

  defp describe_callback({:ok, %Req.Response{status: status}}, base_url),
    do:
      {:fail, "oauth",
       "#{base_url}/v1/openapi.json answered #{status}, not with this daemon's OpenAPI document, so #{base_url}/oauth doesn't reach this daemon; check base_url"}

  defp describe_callback({:error, %Req.TransportError{reason: :timeout}}, base_url),
    do:
      {:fail, "oauth",
       "#{base_url} didn't answer within #{div(@connect_timeout, 1000)} seconds, twice; if the daemon was starting, check again"}

  defp describe_callback({:error, exception}, base_url),
    do:
      {:fail, "oauth",
       "#{base_url} can't be reached: #{Exception.message(exception)}; check base_url"}
end
