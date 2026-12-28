defmodule WardrikDaemon.CLI.Context do
  @moduledoc """
  What every command runs with: directories, environment, orgs, terminal, and `--json`.
  """

  alias WardrikDaemon.CLI.Occupant
  alias WardrikDaemon.CLI.Terminal
  alias WardrikDaemon.Client
  alias WardrikDaemon.CLIToken
  alias WardrikDaemon.Dirs

  @enforce_keys [:dirs, :env, :org, :terminal, :program]
  defstruct @enforce_keys ++ [orgs: [], json?: false]

  @type t() :: %__MODULE__{
          dirs: Dirs.t(),
          env: %{String.t() => String.t()},
          org: String.t(),
          orgs: [String.t()],
          terminal: Terminal.t(),
          program: String.t(),
          json?: boolean()
        }

  @doc "Returns the context for the environment `env`."
  @spec new(%{String.t() => String.t()}) :: t()
  def new(env) do
    dirs = Dirs.new(env)
    config = config(dirs)

    %__MODULE__{
      dirs: dirs,
      env: env,
      org: org(config),
      orgs: orgs(config),
      terminal: Terminal.new(env),
      program: Map.get(env, "WARDRIK_PROGRAM", "wardrik")
    }
  end

  @doc "Writes `answer` as JSON if the command was given `--json`. Otherwise calls `shown` with it."
  @spec show(t(), term(), (term() -> term())) :: :ok
  def show(%__MODULE__{json?: true}, answer, _shown) do
    answer
    |> JSON.encode!()
    |> IO.puts()
  end

  def show(_cx, answer, shown) do
    shown.(answer)
    :ok
  end

  @doc "Writes `said` once a change is done, or the answer as JSON if the command was given `--json`."
  @spec report_done(t(), term(), Owl.Data.t()) :: :ok
  def report_done(cx, answer, said),
    do: show(cx, answer || %{"ok" => true}, fn _answer -> puts(cx, said) end)

  @doc "Writes `data` to the command's terminal."
  @spec puts(t(), Owl.Data.t()) :: :ok
  def puts(cx, data), do: Terminal.puts(cx.terminal, data)

  @doc "Runs the operation `id` on the daemon. Returns its answer, or the reason it failed."
  @spec call(t(), String.t(), map()) :: {:ok, map() | nil} | {:error, String.t()}
  def call(cx, id, input) do
    with {:ok, client} <- client(cx), do: format_result(Client.run(client, id, input))
  end

  @doc """
  Runs the operation `id` on the daemon, and waits for its answer however long it takes. Use it for
  an operation that can take minutes, such as `computers.prepare`.
  """
  @spec await(t(), String.t(), map()) :: {:ok, map() | nil} | {:error, String.t()}
  def await(cx, id, input) do
    with {:ok, client} <- client(cx) do
      options = Keyword.put(client.req_options, :receive_timeout, :infinity)

      %{client | req_options: options}
      |> Client.run(id, input)
      |> format_result()
    end
  end

  @doc "Returns an operation's answer, with its error as a message."
  @spec format_result({:ok, term()} | Client.error()) :: {:ok, term()} | {:error, String.t()}
  def format_result({:ok, answer}), do: {:ok, answer}
  def format_result({:error, _type, message}), do: {:error, message}

  @doc """
  Returns the client that reaches the daemon:

    1. If `WARDRIK_URL` carries a token, the client sends that token. The token is the URL's
       password, such as `https://:wdk_...@agents.example.com`, with any name before it. If the URL
       has no password, the token is its name, such as `https://wdk_...@agents.example.com`.
       `WARDRIK_TOKEN` must not be set too.
    2. If `WARDRIK_URL` and `WARDRIK_TOKEN` are both set, the client sends `WARDRIK_TOKEN` to
       `WARDRIK_URL`.
    3. Otherwise the client uses the URL and token in `cli_token`.
  """
  @spec client(t()) :: {:ok, Client.t()} | {:error, String.t()}
  def client(%__MODULE__{env: %{"WARDRIK_URL" => url} = env} = cx) do
    url
    |> URI.parse()
    |> connect(url, env["WARDRIK_TOKEN"], cx)
  end

  def client(cx), do: read_cli_token(cx)

  defp connect(%URI{userinfo: nil}, _url, nil, cx), do: read_cli_token(cx)

  defp connect(%URI{userinfo: nil}, url, secret, _cx),
    do: {:ok, %Client{url: url, secret: secret}}

  defp connect(uri, _url, nil, _cx), do: read_userinfo(uri)

  defp connect(_uri, _url, _secret, _cx),
    do:
      {:error,
       "WARDRIK_URL and WARDRIK_TOKEN both carry a token. Unset WARDRIK_TOKEN, or remove the token from WARDRIK_URL."}

  defp read_userinfo(%URI{userinfo: userinfo} = uri) do
    {:ok, %Client{url: URI.to_string(%{uri | userinfo: nil}), secret: pick_secret(userinfo)}}
  end

  defp pick_secret(userinfo) do
    case String.split(userinfo, ":", parts: 2) do
      [name, ""] -> URI.decode(name)
      [_name, password] -> URI.decode(password)
      [name] -> URI.decode(name)
    end
  end

  defp read_cli_token(cx) do
    path = Dirs.data_home(cx.dirs, "cli_token")

    case CLIToken.read(path) do
      {:ok, %{url: url, secret: secret}} ->
        {:ok, %Client{url: url, secret: secret, explain: &explain_silence(cx, &1)}}

      :error ->
        {:error,
         explain_running(cx) ||
           "The daemon hasn't started here yet, so there's no token to reach it with. Start it with `#{cx.program} start`."}
    end
  end

  defp explain_silence(cx, url), do: explain_running(cx) || Client.explain_silence(url)

  defp explain_running(cx) do
    occupant = Occupant.find(cx.env)

    if occupant && Occupant.serves?(occupant, cx.env) do
      "The daemon is running (pid #{occupant.pid}) but doesn't answer yet. It's starting up, or stopping. Try again in a few seconds, or see what it logs with `#{cx.program} logs`."
    end
  end

  @doc """
  Returns the ID of agent `given`: a name, such as `triage` in the deployment's org or
  `growth/triage`, or the agent's ID. A name is looked up first, because a name can look like an
  ID.
  """
  @spec agent(t(), String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def agent(cx, given) do
    {org, name} =
      case String.split(given, "/", parts: 2) do
        [org, name] -> {org, name}
        [name] -> {cx.org, name}
      end

    case call(cx, "agents.find", %{"owner" => org, "name" => name}) do
      {:ok, %{"agents" => [%{"id" => id}]}} -> {:ok, id}
      {:ok, %{"agents" => []}} -> find_id(cx, given, {org, name})
      {:error, why} -> {:error, why}
    end
  end

  defp find_id(cx, given, {org, name}) do
    named = names(cx)

    if Map.has_key?(named, given),
      do: {:ok, given},
      else: {:error, "There's no agent #{name} in #{org}."}
  end

  @doc "Returns the IDs of the agents `names` names. `agent/2` finds each one."
  @spec agents(t(), [String.t()]) :: {:ok, [String.t()]} | {:error, String.t()}
  def agents(cx, names) do
    found = Enum.map(names, &agent(cx, &1))

    case Enum.find(found, &match?({:error, _why}, &1)) do
      nil -> {:ok, for({:ok, id} <- found, do: id)}
      error -> error
    end
  end

  @doc "Returns each agent's name by ID: `name` in the deployment's org, `org/name` in another."
  @spec names(t()) :: %{String.t() => map()}
  def names(cx) do
    for org <- [cx.org | cx.orgs],
        {:ok, %{"agents" => agents}} <- [call(cx, "agents.find", %{"owner" => org})],
        agent <- agents,
        into: %{},
        do: {agent["id"], Map.put(agent, "shown", handle_show(cx, agent))}
  end

  defp handle_show(%{org: org}, %{"org" => org, "name" => name}), do: name
  defp handle_show(_cx, %{"org" => org, "name" => name}), do: org <> "/" <> name

  @doc "Puts the `--conversation` of `flags` in `input`, if it's set."
  @spec conversation(map(), map()) :: map()
  def conversation(input, flags), do: put(input, "conversation", flags[:conversation])

  @doc "Returns the owner `flags` name: `--org`, or `--user` in the deployment's org, or else `default`."
  @spec owner(t(), map(), String.t()) :: String.t()
  def owner(cx, flags, default \\ "deployment")
  def owner(_cx, %{org: org}, _default), do: org
  def owner(cx, %{user: user}, _default), do: "#{cx.org}/@#{String.trim_leading(user, "@")}"
  def owner(_cx, _flags, default), do: default

  @doc "Returns a `{name, value}` tuple for each `NAME=VALUE` that the repeated `switch` gives."
  @spec read_pairs(map(), atom()) :: {:ok, [{String.t(), String.t()}]} | {:error, String.t()}
  def read_pairs(flags, switch) do
    pairs =
      flags
      |> Map.get(switch, [])
      |> Enum.map(&String.split(&1, "=", parts: 2))

    if Enum.all?(pairs, &match?([_name, _value], &1)),
      do: {:ok, Enum.map(pairs, &List.to_tuple/1)},
      else: {:error, "Give --#{switch} as NAME=VALUE."}
  end

  @doc """
  Reports what a check operation answered: that `name` can be saved, or the problem, so the
  command exits with status 1.
  """
  @spec report_check(t(), map(), String.t()) :: :ok | {:error, String.t()}
  def report_check(cx, %{"valid" => true} = answer, name),
    do: report_done(cx, answer, "#{name} can be saved.")

  def report_check(_cx, %{"problem" => problem}, _name), do: {:error, problem}

  @doc "Puts `value` in `map` under `key`, unless it's `nil`."
  @spec put(map(), String.t(), term()) :: map()
  def put(map, _key, nil), do: map
  def put(map, key, value), do: Map.put(map, key, value)

  defp config(dirs) do
    path = Dirs.config(dirs, "config.yaml")

    case YamlElixir.read_from_file(path) do
      {:ok, %{} = config} -> config
      _none -> %{}
    end
  end

  defp org(%{"org" => org}) when is_binary(org), do: org
  defp org(_config), do: "default"

  defp orgs(%{"orgs" => %{} = orgs}) do
    orgs
    |> Map.keys()
    |> Enum.reject(&(&1 == "*"))
    |> Enum.sort()
  end

  defp orgs(_config), do: []
end
