defmodule WardrikDaemon.CLI.Init do
  @moduledoc false

  alias WardrikDaemon.CLI.Access
  alias WardrikDaemon.CLI.Answers
  alias WardrikDaemon.CLI.Browser
  alias WardrikDaemon.CLI.Command
  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.CLI.Follow
  alias WardrikDaemon.CLI.Occupant
  alias WardrikDaemon.CLI.Terminal
  alias WardrikDaemon.CLI.Web
  alias WardrikDaemon.CLIToken
  alias WardrikDaemon.Dirs
  alias WardrikDaemon.EnvFile
  alias WardrikDaemon.ModelCatalog
  alias WardrikDaemon.Setup
  alias WardrikDaemon.Setup.Approvals

  @question "In two short sentences, and without calling a tool, say what you can do for me."
  @models %{anthropic: "claude-haiku-4-5"}

  @doc "Returns the `init` command."
  @spec command() :: Command.t()
  def command do
    %Command{
      name: "init",
      group: "Set up",
      switches: [
        org: :string,
        provider: :string,
        model: :string,
        key_from_env: :string,
        yes: :boolean,
        no_service: :boolean,
        no_ask: :boolean,
        set: :keep,
        answers: :string
      ],
      summary: "set up the assistant, its model and key, and the daemon to run it",
      details: [
        "It asks what it needs and never overwrites a file. Without a terminal, use --provider,",
        "--model and --key-from-env VAR. --yes installs the systemd service, --no-service skips",
        "it, and --no-ask skips the first question. --org names the org (default: default).",
        "",
        "Then it offers what it finds here, such as Claude Code for coding. --set KEY=VALUE and",
        "--answers FILE, YAML or - for stdin, answer the offers, as --set coding.claude=true.",
        "Without a terminal, an offer no one answers takes --yes. It never installs anything: it",
        "shows the commands to run."
      ],
      run: &run/3
    }
  end

  defp run([], flags, cx) do
    find_key_variable(cx)

    with {:ok, given} <- Answers.parse_given(flags),
         {:ok, provider, variable} <- provider(flags, cx),
         {:ok, model} <- model(flags, cx, provider),
         {:ok, key} <- key(flags, cx, variable),
         {:ok, configured, asked} <- configure(cx, given, flags, "#{provider}:#{model}"),
         wrote = configured ++ write(cx),
         {:ok, set_up, commands} <- set_up(cx, given, flags, asked),
         cx = %{Context.new(cx.env) | terminal: cx.terminal},
         seal = fn -> seal(cx, variable, key) end,
         needed? = key != nil or flags[:no_ask] != true,
         :ok <- daemon(flags, cx, wrote ++ set_up, seal, needed?),
         :ok <- if(needed?, do: await_assistant(cx), else: :ok),
         :ok <- ask(flags, cx, variable),
         :ok <- browse(cx) do
      next(cx, commands)
    end
  end

  defp set_up(cx, given, flags, asked_before) do
    machine = Setup.Machine.new(cx.env, cx.dirs)

    with {:ok, changes, asked} <-
           Setup.plan(Setup.steps(), machine, Answers.answer(cx, given, flags)),
         :ok <- warn_unasked(cx, Answers.list_unasked(given, asked_before ++ asked)),
         {:ok, done} <- Setup.apply(changes, cx.dirs) do
      for {said, path} when said in [:wrote, :kept] <- done,
          do: Context.puts(cx, say(said, path))

      {:ok, for({:wrote, path} <- done, do: path),
       for({:command, command, why} <- done, do: {command, why})}
    end
  end

  defp warn_unasked(cx, lines),
    do: Enum.each(lines, &Context.puts(cx, [Owl.Data.tag("! ", :yellow), &1]))

  defp say(:wrote, path), do: [Owl.Data.tag("Wrote", :green), " ", path]
  defp say(:kept, path), do: [Owl.Data.tag("Kept ", :light_black), " ", path]

  defp find_key_variable(cx) do
    case for(
           {_provider, variable} <- ModelCatalog.list_providers(),
           cx.env[variable],
           uniq: true,
           do: variable
         ) do
      [] -> Context.puts(cx, "Found no model provider's key here.")
      keys -> Context.puts(cx, "Found #{Enum.join(keys, ", ")} here.")
    end
  end

  defp provider(%{provider: name}, _cx) do
    case Enum.find(ModelCatalog.list_providers(), &(Atom.to_string(elem(&1, 0)) == name)) do
      {provider, variable} -> {:ok, provider, variable}
      nil -> {:error, "--provider #{name} isn't a model provider Wardrik calls."}
    end
  end

  defp provider(_flags, %{terminal: %Terminal{input?: true}} = cx) do
    {keyed, rest} = Enum.split_with(ModelCatalog.list_providers(), &cx.env[elem(&1, 1)])

    {provider, variable} =
      Owl.IO.select(keyed ++ rest,
        label: "Which model provider?",
        render_as: fn {provider, variable} ->
          if cx.env[variable],
            do: "#{provider}, whose #{variable} is set here",
            else: "#{provider}"
        end
      )

    {:ok, provider, variable}
  end

  defp provider(_flags, _cx),
    do:
      {:error,
       "There's no terminal to ask which model provider. Pass --provider, as --provider anthropic."}

  defp model(%{model: model}, _cx, provider) do
    if model?(provider, model),
      do: {:ok, model},
      else: {:error, "#{provider} has no model #{model}. Its newest are #{newest(provider)}."}
  end

  defp model(_flags, %{terminal: %Terminal{input?: true}} = cx, provider) do
    default = default(provider)

    model =
      Owl.IO.input(label: "Which model? #{default} unless you name another.", optional: true) ||
        default

    if model?(provider, model) do
      {:ok, model}
    else
      Context.puts(cx, "#{provider} has no model #{model}. Its newest are #{newest(provider)}.")
      model(%{}, cx, provider)
    end
  end

  defp model(_flags, _cx, provider), do: {:ok, default(provider)}

  defp default(provider), do: Map.get_lazy(@models, provider, fn -> hd(list_models(provider)) end)

  defp model?(provider, model), do: match?({:ok, _model}, LLMDB.model({provider, model}))

  defp list_models(provider) do
    provider
    |> ModelCatalog.list_models()
    |> Enum.map(& &1.id)
  end

  defp newest(provider) do
    provider
    |> list_models()
    |> Enum.take(5)
    |> Enum.join(", ")
  end

  defp key(%{key_from_env: from}, cx, _variable) do
    case cx.env[from] do
      nil -> {:error, "--key-from-env #{from} names a variable this environment doesn't set."}
      key -> {:ok, key}
    end
  end

  defp key(_flags, cx, variable) do
    saved = EnvFile.load(cx.dirs.env_file, %{})

    cond do
      Map.has_key?(saved, variable) ->
        Context.puts(cx, "#{variable} is read from #{cx.dirs.env_file}.")
        {:ok, nil}

      key = cx.env[variable] ->
        Context.puts(cx, "#{variable} is set here, so it's sealed in the vault for the daemon.")
        {:ok, key}

      cx.terminal.input? ->
        read_secret(cx, variable)

      true ->
        {:error,
         "There's no terminal to ask for #{variable}. Set it, or pass --key-from-env VAR."}
    end
  end

  defp read_secret(cx, variable) do
    case Terminal.secret(cx.terminal, "#{variable}, not shown as you type: ") do
      nil ->
        Context.puts(
          cx,
          "No key, so the assistant can't answer until #{cx.program} vault put #{variable} --for api_key seals one."
        )

        {:ok, nil}

      key ->
        {:ok, key}
    end
  end

  # config.yaml is written once, with the policy the approvals question names; one that's there
  # is kept as it is, and nothing is asked.
  defp configure(cx, given, flags, model) do
    path = Dirs.config(cx.dirs, "config.yaml")

    if File.exists?(path) do
      Context.puts(cx, say(:kept, path))
      warn_unmodelled(cx, model)
      {:ok, [], []}
    else
      write_config(cx, given, flags, model)
    end
  end

  defp write_config(cx, given, flags, model) do
    question = Approvals.question()
    search? = Map.has_key?(cx.env, "BRAVE_API_KEY")
    org = Map.get(flags, :org, "default")

    with {:ok, policy} <- Answers.answer(cx, given, flags).(question) do
      {policy_path, policy_text} = Approvals.policy_file(policy)

      wrote =
        for {name, text} <- [
              {"config.yaml", config(org, model, policy, search?)},
              {policy_path, policy_text}
            ],
            written?(cx, Dirs.config(cx.dirs, name), text, 0o644),
            do: name

      {:ok, wrote, [question.key]}
    end
  end

  defp warn_unmodelled(cx, model) do
    unless modelled?(cx.dirs),
      do:
        Context.puts(
          cx,
          "config.yaml names no default model, so the assistant has none. Add it:\n" <>
            "  defaults:\n    model: #{model}"
        )
  end

  defp write(cx) do
    for {name, text, mode} <- [
          {"agents/assistant.md", assistant(), 0o644},
          {"env", env(), 0o600}
        ],
        written?(cx, Dirs.config(cx.dirs, name), text, mode),
        do: name
  end

  defp modelled?(dirs) do
    path = Dirs.config(dirs, "config.yaml")
    match?({:ok, %{"defaults" => %{"model" => _model}}}, YamlElixir.read_from_file(path))
  end

  defp written?(cx, path, text, mode) do
    if File.exists?(path) do
      Context.puts(cx, say(:kept, path))
      false
    else
      path
      |> Path.dirname()
      |> File.mkdir_p!()

      File.write!(path, text)
      File.chmod!(path, mode)
      Context.puts(cx, say(:wrote, path))
      true
    end
  end

  # A reload that finds config.yaml changed restarts the daemon after it answers, so a running
  # daemon is given the key first.
  defp daemon(flags, cx, wrote, seal, needed?) do
    case Context.call(cx, "deployment.nodes", %{}) do
      {:ok, _nodes} -> with :ok <- elsewhere(cx), :ok <- seal.(), do: running(cx, wrote)
      {:error, _down} -> with :ok <- vacant(cx), :ok <- start(flags, cx, needed?), do: seal.()
    end
  end

  # The daemon this CLI reaches runs from another release, as a checkout's or an older install's.
  defp elsewhere(%{env: %{"WARDRIK_SCRIPT" => script}} = cx) do
    ours =
      script
      |> Path.dirname()
      |> Path.dirname()

    case Occupant.find(cx.env) do
      %Occupant{root: root} = occupant when root != ours ->
        Context.puts(cx, [
          Owl.Data.tag("! ", :yellow),
          Occupant.describe_occupant(occupant, cx.env, cx.program, true)
        ])

      _ours ->
        :ok
    end
  end

  defp elsewhere(_cx), do: :ok

  # A node this CLI can't reach holds the name a new daemon would take, so it couldn't start.
  defp vacant(cx) do
    case Occupant.find(cx.env) do
      nil -> :ok
      occupant -> {:error, Occupant.describe_occupant(occupant, cx.env, cx.program, false)}
    end
  end

  defp running(_cx, []), do: :ok

  defp running(cx, wrote) do
    token = read_token(cx)
    answer = Context.call(cx, "deployment.reload", %{})

    with :ok <- reload(cx, answer),
         do: if(restarts?(cx, wrote), do: await_restart(cx, token), else: :ok)
  end

  defp restarts?(cx, wrote) do
    wrote
    |> Enum.map(&Path.relative_to(&1, cx.dirs.config))
    |> Enum.any?(&(&1 == "config.yaml" or String.starts_with?(&1, "policies/")))
  end

  defp await_restart(cx, token) do
    _restarted =
      Terminal.spinning(cx.terminal, "Waiting for the daemon to restart", fn ->
        retry(60, fn -> find_new_token(cx, token) end)
      end)

    answer(cx)
  end

  defp find_new_token(cx, last) do
    case read_token(cx) do
      ^last -> {:error, "The daemon hasn't restarted."}
      :error -> {:error, "The daemon has no token."}
      {:ok, token} -> {:ok, token}
    end
  end

  defp read_token(cx) do
    cx.dirs
    |> Dirs.data_home("cli_token")
    |> CLIToken.read()
  end

  defp reload(cx, {:ok, answer}) do
    Context.puts(cx, "The daemon runs, and read what init wrote.")

    for problem <- Map.get(answer, "problems", []),
        do: Context.puts(cx, [Owl.Data.tag("! ", :yellow), "Wardrik ", problem])

    :ok
  end

  defp reload(_cx, {:error, why}), do: {:error, why}

  defp start(flags, %{env: %{"WARDRIK_SCRIPT" => script}} = cx, needed?) do
    args = if service?(flags, cx), do: ["service", "install"], else: ["start"]

    case System.cmd(script, args, into: IO.stream(), stderr_to_stdout: true) do
      {_output, 0} -> if needed?, do: answer(cx), else: :ok
      {_output, _failed} -> {:error, "#{cx.program} #{Enum.join(args, " ")} failed."}
    end
  end

  defp start(_flags, _cx, _needed?),
    do:
      {:error,
       "The daemon isn't running. Start it, as with mix wardrik serve, and run init again."}

  defp service?(%{no_service: true}, _cx), do: false

  defp service?(flags, cx) do
    systemd?() and
      if cx.terminal.input?,
        do: Owl.IO.confirm(message: "Run the daemon as a systemd user service?", default: true),
        else: flags[:yes] == true
  end

  defp systemd? do
    System.find_executable("systemctl") != nil and
      match?(
        {_out, 0},
        System.cmd("systemctl", ["--user", "show-environment"], stderr_to_stdout: true)
      )
  end

  defp answer(cx) do
    answered =
      Terminal.spinning(cx.terminal, "Waiting for the daemon to answer", fn ->
        retry(60, fn -> Context.call(cx, "deployment.nodes", %{}) end)
      end)

    case answered do
      {:ok, _nodes} -> :ok
      {:error, _silent} -> {:error, "The daemon didn't answer in a minute. #{log(cx)}"}
    end
  end

  defp retry(1, check), do: check.()

  defp retry(tries, check) do
    with {:error, _why} <- check.() do
      Process.sleep(1_000)
      retry(tries - 1, check)
    end
  end

  defp log(cx) do
    pattern = Path.join([cx.dirs.state, "log", "erlang.log.*"])

    case Path.wildcard(pattern) do
      [] ->
        "It logged nothing to #{Path.join(cx.dirs.state, "log")}."

      logs ->
        log = Enum.max_by(logs, &File.stat!(&1, time: :posix).mtime)

        last =
          log
          |> File.read!()
          |> String.split("\n", trim: true)
          |> Enum.take(-10)

        "The end of its log, #{log}:\n\n  #{Enum.join(last, "\n  ")}\n\nMore: #{cx.program} logs"
    end
  end

  defp seal(_cx, _variable, nil), do: :ok

  defp seal(cx, variable, key),
    do: Access.seal(cx, owner: "deployment", name: variable, value: key, purpose: "api_key")

  defp ask(%{no_ask: true}, _cx, _variable), do: :ok

  defp ask(_flags, cx, variable) do
    Context.puts(cx, "Asking the assistant: #{@question}")
    with {:ok, id} <- Context.agent(cx, "assistant"), do: ask_assistant(cx, id, variable)
  end

  defp await_assistant(cx) do
    found =
      Terminal.spinning(cx.terminal, "Waiting for the assistant", fn ->
        retry(60, fn -> Context.agent(cx, "assistant") end)
      end)

    with {:ok, _id} <- found, do: :ok
  end

  defp ask_assistant(cx, id, variable) do
    with {:error, why} <- Follow.turn(cx, agent: id, name: "assistant", text: @question),
         do:
           {:error,
            "The assistant didn't answer: #{why} The usual reason is its key, which " <>
              "#{cx.program} vault put #{variable} --for api_key seals again."}
  end

  # Offered to a person at a terminal, where a browser opens.
  defp browse(%{terminal: %Terminal{input?: true}} = cx) do
    if Browser.opens?(cx.env) and
         Owl.IO.confirm(message: "Open the chat in your browser?", default: true),
       do: with({:ok, id} <- Context.agent(cx, "assistant"), do: Web.open(cx, id)),
       else: :ok
  end

  defp browse(_cx), do: :ok

  defp next(cx, commands) do
    Context.puts(cx, [
      "\n",
      Owl.Box.new(
        to_run(commands) ++
          [
            "Chat with it in your browser:\n",
            Owl.Data.tag("#{cx.program} web", :cyan),
            "\n\nOr tell it what you want done here:\n",
            Owl.Data.tag(
              ~s(#{cx.program} ask assistant "Tell me when https://github.blog/changelog/feed/ has a new post"),
              :cyan
            ),
            "\n\nIt proposes the work, and waits for you: ",
            Owl.Data.tag("#{cx.program} approval", :cyan)
          ],
        title: " Next ",
        border_style: :solid_rounded,
        padding_x: 1,
        max_width: min(cx.terminal.width, 100),
        word_wrap: :normal
      )
    ])
  end

  defp to_run([]), do: []

  defp to_run(commands) do
    ["Run these yourself:\n"] ++
      Enum.flat_map(commands, fn {command, why} ->
        [Owl.Data.tag(command, :cyan), "\n", Owl.Data.tag(why, :light_black), "\n"]
      end) ++ ["\n"]
  end

  defp config(org, model, policy, search?) do
    """
    # What the daemon reads as it starts. Restart it after a change.
    org: #{org}

    defaults:
      model: #{model}
      # How much agents do without asking you: policies/#{policy}.yaml.
      policy: #{policy}

    http:
      port: 4747

    # The assistant makes, changes, reads, asks, stops and forgets the org's agents, its workers,
    # and reads their runs. It reads and saves the org's MCP servers, notify targets, OAuth apps,
    # computers, APIs, channels, policies and knowledge, and removes policies. Each change waits
    # until a person approves it, as its policy says. It lists secrets by name.
    roles:
      workers:
        rules:
          - {verbs: [create, define, trigger_set, trigger_remove, trigger_pause, trigger_resume,
            instructions_set, context_set, notify_set, describe, read, ask, events, stop, cancel,
            clear, forget], kinds: [agent]}
          - {verbs: [read, put], kinds: [mcp_server, notify_target, provider, policy, computer,
            knowledge, api, channel]}
          - {verbs: [delete], kinds: [policy]}
          - {verbs: [read], kinds: [secret]}
      # It runs the deployment: it reads its nodes, resource use and audit, saves its settings and
      # model prices, reloads config.yaml, moves agents between nodes, and saves the servers,
      # notify targets, OAuth apps, computers, APIs and channels that every org uses.
      maintainer:
        rules:
          - {verbs: [nodes, runtime, audit, activity, read, save, put, delete, reload, move],
            kinds: [deployment]}
          - {verbs: [read, put], kinds: [mcp_server, notify_target, provider, computer, api,
            channel, policy, knowledge]}
          - {verbs: [read], kinds: [secret]}
    bindings:
      - {org: #{org}, role: workers, subjects: [agent:assistant]}
      - {org: deployment, role: maintainer, subjects: [agent:assistant]}

    # Orgs and people may add MCP servers and webhooks at public https URLs alone. For local
    # development, with servers on this machine or network, uncomment this. Never in production.
    # allow_private_urls: true

    """ <> brave(search?)
  end

  defp brave(true) do
    """
    # web_search searches the web through Brave with this key.
    brave:
      api_key: ${BRAVE_API_KEY}
    """
  end

  defp brave(false) do
    """
    # web_search searches the web through Brave. To turn it on, seal a key with
    # `wardrik vault put BRAVE_API_KEY --for api_key`, or set BRAVE_API_KEY in env and uncomment
    # these lines. Until then, the assistant says how.
    # brave:
    #   api_key: ${BRAVE_API_KEY}
    """
  end

  # Named reads in place of ops/read, so that tools_open can list each one by name.
  @tools ~w(self/* agents/* agent_create org_agent_create ops/agent.runs ops/agent.timeline ops/agent.resolved
            ops/interrupts.list ops/deployment.runtime ops/agent.trigger_pause
            ops/agent.trigger_resume ops/policies.list ops/policies.check ops/policies.put
            ops/agent.policy_replay ops/policies.remove ops/knowledge.list ops/knowledge.put
            ops/agent.stop ops/agent.cancel ops/agent.clear ops/agent.forget ops/agent.move
            ops/prices.list ops/prices.put ops/prices.remove ops/deployment.reload ops/audit.list
            ops/connections.list ops/connections.connect ops/connections.disconnect
            settings help files web_search run_lua)
  @listed Enum.join(@tools, ", ")

  @doc "Returns the tools the assistant `init` writes has. The doctor names any a file leaves out."
  @spec assistant_tools() :: [String.t()]
  def assistant_tools, do: @tools

  # Every 6 hours it checks how things run, and fixes what its calls can. Each check is a model
  # call with its tools, tens of thousands of tokens. Its policy is the default the approvals
  # question writes.
  defp assistant do
    front_door = Application.app_dir(:wardrik_daemon, "priv/front_door.md")

    """
    ---
    description: "Turns what people ask for into work that runs."
    tools: [#{@listed}]
    context: [MEMORY.md]
    idle_timeout: infinity
    triggers:
      - name: check
        every: 6h
        prompt: >-
          Check how things run: the runs of the workers you set up, calls that wait on a person,
          the doctor's checks, and each node's memory. Fix what a call of yours can fix, and say
          what you did and what needs a person. When nothing does, answer NO_REPLY.
    ---
    """ <> File.read!(front_door)
  end

  defp env do
    """
    # Keys the daemon reads where its environment doesn't set them, one NAME=value a line.
    # ANTHROPIC_API_KEY=sk-ant-...
    # BRAVE_API_KEY=...
    """
  end
end
