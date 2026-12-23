defmodule WardrikDaemon.CLI.Packs do
  @moduledoc false

  alias WardrikDaemon.CLI.Answers
  alias WardrikDaemon.CLI.Command
  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.CLI.Follow
  alias WardrikDaemon.CLI.Restart
  alias WardrikDaemon.CLI.Table
  alias WardrikDaemon.CLI.Terminal
  alias WardrikDaemon.Setup

  @repository "https://github.com/wardrik-dev/packs"
  @tarball "https://codeload.github.com/wardrik-dev/packs/tar.gz/refs/heads/main"
  @owner [org: :string, user: :string]
  @local %{
    "checkouts" => "checkouts",
    "roles" => "roles",
    "bindings" => "bindings",
    "workspace" => "workspace.shared"
  }

  @doc "Returns the commands on packs."
  @spec commands() :: [Command.t()]
  def commands do
    [
      %Command{
        name: "pack install",
        group: "Packs",
        arguments: "NAME|PATH",
        switches:
          [as: :string, prefix: :string, set: :keep, answers: :string, yes: :boolean] ++ @owner,
        count: 1,
        summary: "install a pack of agents from #{@repository}, or from a folder",
        details: [
          "NAME is a pack in #{@repository}, read from its main branch. A PATH has a /, as",
          "./my-pack, and names a folder in the same format. Installing copies the pack: a later",
          "version of it doesn't change what you installed.",
          "It shows each agent's tools and triggers, what its policy lets it do without asking,",
          "and what the pack needs, and asks before it changes anything. Then it asks the pack's",
          "questions, each secret that the vault doesn't hold, not showing what you type, and",
          "which MCP servers each account uses. --set NAME=VALUE and --answers FILE answer",
          "questions, as --set accounts.mail=mail_work,mail_home does for an account.",
          "A pack's local settings are added to config.yaml, and the daemon restarts, before",
          "the rest is installed. Then it follows the answer to the pack's first message.",
          "--as NAME names the agent of a one-agent pack. --prefix PREFIX goes before the name",
          "of every agent. Its policies and notify targets are renamed to match.",
          "--yes installs without asking first. The agents are the deployment's org's, or",
          "--org's or --user's."
        ],
        run: &install/3
      }
    ]
  end

  defp install([source], flags, cx) do
    owner = Context.owner(cx, flags, cx.org)

    with {:ok, given} <- Answers.parse_given(flags),
         {:ok, files} <- read_pack(source),
         input = build_input(cx, flags, owner, files, given),
         {:ok, preview} <- Context.call(cx, "packs.preview", input),
         :ok <- show_preview(cx, preview),
         :ok <- confirm(cx, flags, preview),
         {:ok, input} <- complete_input(cx, flags, given, input, preview),
         {:ok, preview} <- Context.call(cx, "packs.preview", input),
         :ok <- check_installable(preview),
         :ok <- add_local(cx, preview),
         {:ok, installed} <- Context.call(cx, "packs.install", input),
         :ok <- show_installed(cx, preview, installed),
         do: follow_first_ask(cx, preview, installed)
  end

  defp read_pack(source) do
    if String.contains?(source, "/"),
      do: read_folder(Path.expand(source)),
      else: download(source)
  end

  defp read_folder(path) do
    if File.dir?(path),
      do: {:ok, collect_texts(path)},
      else: {:error, "There's no folder at #{path}."}
  end

  defp collect_texts(path) do
    pattern = Path.join(path, "**/*")

    for file <- Path.wildcard(pattern),
        File.regular?(file),
        text = File.read!(file),
        String.valid?(text),
        into: %{},
        do: {Path.relative_to(file, path), text}
  end

  defp download(name) do
    with :ok <- check_name(name),
         {:ok, body} <- fetch_tarball(),
         do: select_pack(body, name)
  end

  defp check_name(name) do
    if Regex.match?(~r/\A[a-z0-9][a-z0-9-]*\z/, name),
      do: :ok,
      else:
        {:error,
         "#{name} isn't a pack's name. A name has lower-case letters, digits and -, and a path has a /."}
  end

  defp fetch_tarball do
    case Req.get(@tarball, decode_body: false) do
      {:ok, %{status: 200, body: body}} ->
        {:ok, body}

      {:ok, %{status: status}} ->
        {:error, "GitHub answered #{status} for #{@tarball}."}

      {:error, error} ->
        {:error, "Couldn't download #{@tarball}: #{Exception.message(error)}"}
    end
  end

  @doc false
  @spec select_pack(binary(), String.t()) :: {:ok, map()} | {:error, String.t()}
  def select_pack(tarball, name) do
    {:ok, entries} = :erl_tar.extract({:binary, tarball}, [:memory, :compressed])

    files =
      for {path, text} <- entries,
          [_root, ^name | rest] <- [split_path(path)],
          rest != [],
          String.valid?(text),
          into: %{},
          do: {Path.join(rest), text}

    if Map.has_key?(files, "pack.yaml"),
      do: {:ok, files},
      else: {:error, "There's no pack #{name} in #{@repository}."}
  end

  defp split_path(path) do
    path
    |> to_string()
    |> Path.split()
  end

  defp build_input(cx, flags, owner, files, given) do
    answers =
      given
      |> Map.reject(fn {key, _value} -> String.starts_with?(key, "accounts.") end)
      |> Map.new(fn {key, value} -> {key, to_string(value)} end)
      |> Context.put("timezone", given["timezone"] || read_timezone(cx))

    %{"owner" => owner, "files" => files, "answers" => answers}
    |> Context.put("as", flags[:as])
    |> Context.put("prefix", flags[:prefix])
  end

  defp read_timezone(%{env: %{"TZ" => zone}}) when zone != "", do: String.trim_leading(zone, ":")

  defp read_timezone(_cx) do
    with {:ok, target} <- File.read_link("/etc/localtime"),
         [_dir, zone] <- String.split(target, "zoneinfo/", parts: 2) do
      zone
    else
      _unknown -> nil
    end
  end

  defp show_preview(%{json?: true}, _preview), do: :ok

  defp show_preview(cx, preview) do
    Context.puts(cx, Owl.Data.tag("#{preview["name"]} #{preview["version"]}", [:bright, :cyan]))
    Context.puts(cx, preview["summary"] || "")
    Context.puts(cx, "")

    Table.print(cx,
      header: ["AGENT", "TOOLS", "TRIGGERS", "POLICY"],
      rows: Enum.map(preview["agents"], &describe_agent/1),
      empty: "It has no agents."
    )

    show_workflows(cx, preview["workflows"])
    Enum.each(preview["policies"], &show_policy(cx, &1))
    show_needs(cx, preview["needs"])
  end

  defp show_workflows(_cx, []), do: :ok

  defp show_workflows(cx, workflows) do
    Context.puts(cx, "")

    Table.print(cx,
      header: ["WORKFLOW", "JOBS", "STARTS"],
      rows: Enum.map(workflows, &describe_workflow/1),
      empty: ""
    )
  end

  defp describe_workflow(%{"name" => name, "workflow" => workflow}) do
    jobs =
      workflow
      |> list_jobs()
      |> Enum.join(", ")

    [name, jobs, describe_starts(Map.get(workflow, "on", %{}))]
  end

  defp list_jobs(workflow) do
    case Wardrik.Workflow.decode(workflow) do
      {:ok, decoded} -> Enum.map(decoded.jobs, & &1.id)
      {:error, _why} -> Map.keys(workflow["jobs"] || %{})
    end
  end

  defp describe_starts(on) when is_map(on) do
    schedules = for %{"cron" => cron} <- List.wrap(on["schedule"]), do: "every #{cron}"
    webhook = if is_map(on["webhook"]), do: ["a webhook"], else: []

    Enum.join(["by hand" | schedules ++ webhook], ", ")
  end

  defp describe_starts(_on), do: "by hand"

  defp describe_agent(agent) do
    triggers = Enum.map_join(agent["triggers"], ", ", &describe_trigger/1)
    [agent["name"], Enum.join(agent["tools"], ", "), triggers, agent["policy"]]
  end

  defp describe_trigger(%{"name" => name, "every" => every}), do: "#{name} (every #{every})"
  defp describe_trigger(%{"name" => name}), do: name

  defp show_policy(cx, %{"name" => name, "policy" => policy}) do
    Context.puts(cx, "")
    Context.puts(cx, Owl.Data.tag("Policy #{name}", :cyan))

    Table.pairs(cx, [
      {"runs without asking", list_calls(policy["allow"])},
      {"asks you first", list_calls(policy["ask"])},
      {"is refused", list_calls(policy["deny"])},
      {"anything else", describe_default(policy["default"])},
      {"budget", describe_budget(policy["budget"])}
    ])
  end

  defp list_calls(calls) when is_map(calls),
    do: Enum.map_join(calls, ", ", fn {call, _why} -> call end)

  defp list_calls(calls) when is_list(calls), do: Enum.join(calls, ", ")
  defp list_calls(_none), do: nil

  defp describe_default(%{} = default),
    do: Enum.map_join(default, ", ", fn {calls, decision} -> "#{calls}: #{decision}" end)

  defp describe_default(default), do: default

  defp describe_budget(%{"tokens" => tokens} = budget),
    do: "#{tokens} tokens a #{budget["per"] || "run"}"

  defp describe_budget(budget) when is_map(budget), do: JSON.encode!(budget)
  defp describe_budget(_none), do: nil

  defp show_needs(cx, needs) when map_size(needs) == 0, do: Context.puts(cx, "")

  defp show_needs(cx, needs) do
    Context.puts(cx, "")
    Context.puts(cx, Owl.Data.tag("It needs", :cyan))

    Table.pairs(cx, [
      {"secrets", Enum.map_join(Map.get(needs, "secrets", []), ", ", & &1["name"])},
      {"accounts", describe_accounts(needs["accounts"])},
      {"servers", list_names(needs["servers"])},
      {"APIs", list_names(needs["apis"])},
      {"computers", list_names(needs["computers"])},
      {"notify targets", list_names(needs["notify_targets"])},
      {"config.yaml", describe_local(needs["local"])}
    ])

    Context.puts(cx, "")
  end

  defp describe_accounts(nil), do: nil

  defp describe_accounts(accounts),
    do: Enum.map_join(accounts, ", ", fn {slot, account} -> "#{slot} (#{account["app"]})" end)

  defp list_names(nil), do: nil

  defp list_names(entries), do: Enum.map_join(entries, ", ", fn {name, _entry} -> name end)

  defp describe_local(nil), do: nil

  defp describe_local(local) do
    local
    |> Map.keys()
    |> Enum.sort()
    |> Enum.join(", ")
  end

  defp confirm(_cx, %{yes: true}, _preview), do: :ok

  defp confirm(%{terminal: %{input?: true}}, _flags, preview) do
    if Owl.IO.confirm(message: "Install #{preview["name"]}?", default: true),
      do: :ok,
      else: {:error, "Nothing was installed."}
  end

  defp confirm(cx, _flags, _preview),
    do: {:error, "Give --yes to install without a terminal: #{cx.program} pack install ... --yes"}

  defp complete_input(cx, flags, given, input, preview) do
    needs = preview["needs"]

    with {:ok, answers} <- ask_inputs(cx, given, preview["inputs"]),
         {:ok, secrets} <- ask_secrets(cx, needs, preview["missing"]["secrets"]),
         {:ok, accounts} <- ask_accounts(cx, flags, given, Map.get(needs, "accounts", %{})) do
      {:ok,
       input
       |> Map.update!("answers", &Map.merge(answers, &1))
       |> Map.put("secrets", secrets)
       |> Map.put("accounts", accounts)}
    end
  end

  defp ask_inputs(cx, given, inputs) do
    Enum.reduce_while(inputs, {:ok, %{}}, fn input, {:ok, answers} ->
      case answer_input(cx, given, input) do
        {:ok, answer} -> {:cont, {:ok, Map.put(answers, input["name"], answer)}}
        {:error, why} -> {:halt, {:error, why}}
      end
    end)
  end

  defp answer_input(_cx, given, %{"name" => name}) when is_map_key(given, name),
    do: {:ok, to_string(given[name])}

  defp answer_input(%{terminal: %{input?: true}} = cx, _given, input) do
    hint = input["default"] || input["example"]
    prompt = if hint, do: "#{input["ask"]} (#{hint}) ", else: "#{input["ask"]} "

    case Terminal.ask(cx.terminal, prompt) do
      nil -> answer_default(input)
      answer -> {:ok, answer}
    end
  end

  defp answer_input(_cx, _given, input), do: answer_default(input)

  defp answer_default(%{"default" => default}), do: {:ok, to_string(default)}

  defp answer_default(%{"name" => name}),
    do: {:error, "The pack asks #{name}. Answer it with --set #{name}=VALUE, or at a terminal."}

  defp ask_secrets(cx, needs, missing) do
    asked = for secret <- Map.get(needs, "secrets", []), secret["name"] in missing, do: secret

    Enum.reduce_while(asked, {:ok, %{}}, fn secret, {:ok, values} ->
      case read_secret(cx, secret) do
        {:ok, value} -> {:cont, {:ok, Map.put(values, secret["name"], value)}}
        {:error, why} -> {:halt, {:error, why}}
      end
    end)
  end

  defp read_secret(%{env: env} = cx, %{"name" => name}) when is_map_key(env, name) do
    Context.puts(cx, "#{name} is set here, so it's sealed in the vault for the pack.")
    {:ok, env[name]}
  end

  defp read_secret(%{terminal: %{input?: true}} = cx, %{"name" => name} = secret) do
    Context.puts(cx, Owl.Data.tag(name, :cyan))
    if secret["ask"], do: Context.puts(cx, "  " <> secret["ask"])

    case Terminal.secret(cx.terminal, "#{name}, not shown as you type: ") do
      nil -> {:error, "#{name} wasn't given, so nothing was installed."}
      value -> {:ok, value}
    end
  end

  defp read_secret(_cx, %{"name" => name}),
    do:
      {:error,
       "The pack needs the secret #{name}. Set #{name} in the environment, or run this at a terminal."}

  defp ask_accounts(_cx, _flags, _given, slots) when map_size(slots) == 0, do: {:ok, %{}}

  defp ask_accounts(cx, flags, given, slots) do
    with {:ok, servers} <- list_servers(cx, flags) do
      slots
      |> Enum.sort()
      |> Enum.reduce_while({:ok, %{}}, &choose_account(&1, &2, {cx, given, servers}))
    end
  end

  defp choose_account({slot, account}, {:ok, accounts}, {cx, given, servers}) do
    case choose_servers(cx, given, servers, slot, account) do
      {:ok, names} -> {:cont, {:ok, Map.put(accounts, slot, names)}}
      {:error, why} -> {:halt, {:error, why}}
    end
  end

  defp list_servers(cx, flags) do
    owner = Context.owner(cx, flags, cx.org)

    with {:ok, %{"servers" => own}} <- Context.call(cx, "servers.list", %{"owner" => owner}),
         {:ok, %{"servers" => deployment}} <-
           Context.call(cx, "servers.list", %{"owner" => "deployment"}) do
      declared = for %{"source" => "config"} = server <- deployment, do: server
      {:ok, Enum.uniq_by(own ++ declared, & &1["name"])}
    end
  end

  defp choose_servers(_cx, given, _servers, slot, _account)
       when is_map_key(given, "accounts." <> slot),
       do: {:ok, split_names(given["accounts." <> slot])}

  defp choose_servers(cx, _given, [], slot, account),
    do:
      {:error,
       "The account #{slot} needs an MCP server for #{account["app"]}, and there's none. " <>
         "Add one with #{cx.program} server save NAME --url URL --oauth, then install again."}

  defp choose_servers(%{terminal: %{input?: true}} = cx, _given, servers, slot, account) do
    show_servers(cx, servers, slot, account)
    default = if Enum.any?(servers, &(&1["name"] == slot)), do: slot
    answer = Terminal.ask(cx.terminal, ask_servers(account, default))
    read_servers(answer, default, slot)
  end

  defp choose_servers(_cx, _given, _servers, slot, _account),
    do:
      {:error,
       "The pack needs an MCP server for the account #{slot}. Give it with --set accounts.#{slot}=SERVER."}

  defp show_servers(cx, servers, slot, account) do
    Context.puts(cx, Owl.Data.tag("Account #{slot}, for #{account["app"]}", :cyan))
    if account["about"], do: Context.puts(cx, "  " <> account["about"])
    rows = Enum.map(servers, &[&1["name"], &1["url"]])
    Table.print(cx, header: ["SERVER", "URL"], rows: rows, empty: "")
  end

  defp ask_servers(%{"many" => true}, default), do: "Which servers, with commas?#{hint(default)} "
  defp ask_servers(_account, default), do: "Which server?#{hint(default)} "

  defp hint(nil), do: ""
  defp hint(default), do: " (#{default})"

  defp read_servers(nil, nil, slot),
    do: {:error, "The account #{slot} wasn't given a server, so nothing was installed."}

  defp read_servers(nil, default, _slot), do: {:ok, [default]}
  defp read_servers(names, _default, _slot), do: {:ok, split_names(names)}

  defp split_names(names) do
    names
    |> to_string()
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)
  end

  defp check_installable(%{"missing" => missing, "taken" => taken}) do
    gaps = for {kind, [_name | _more] = names} <- missing, kind != "local", do: {kind, names}
    clashes = for {kind, [_name | _more] = names} <- taken, do: {kind, names}

    cond do
      gaps != [] ->
        {:error, "The pack still needs #{describe_kinds(gaps)}, so nothing was installed."}

      clashes != [] ->
        {:error,
         "These names are taken: #{describe_kinds(clashes)}. Install it with --as NAME or " <>
           "--prefix PREFIX."}

      true ->
        :ok
    end
  end

  defp describe_kinds(kinds),
    do: Enum.map_join(kinds, "; ", fn {kind, names} -> "#{kind}: #{Enum.join(names, ", ")}" end)

  defp add_local(_cx, %{"missing" => %{"local" => []}}), do: :ok

  defp add_local(cx, %{"missing" => %{"local" => missing}, "needs" => %{"local" => local}}) do
    with :ok <- check_addable(cx, missing),
         changes = build_changes(local),
         {:ok, done} <- Setup.apply(changes, cx.dirs) do
      wrote = for {:wrote, path} <- done, do: path
      say_wrote(cx, wrote)
      reload(cx, wrote)
    end
  end

  defp check_addable(cx, missing) do
    keys = for path <- missing, [key | _rest] = String.split(path, "."), do: key

    cond do
      "harnesses" in keys ->
        harnesses = Enum.join(for("harnesses." <> name <- missing, do: name), ", ")

        {:error,
         "config.yaml has no harness #{harnesses}. A harness's command is a " <>
           "path on this machine, so add it yourself, as #{cx.program} init does for Claude " <>
           "Code, then install again."}

      unknown = Enum.find(keys, &(not Map.has_key?(@local, &1))) ->
        {:error, "The pack needs the local setting #{unknown}, which #{cx.program} can't add."}

      true ->
        :ok
    end
  end

  defp build_changes(local) do
    for {key, value} <- Enum.sort(local),
        Map.has_key?(@local, key),
        change <- build_change(key, value),
        do: change
  end

  defp build_change("bindings", bindings),
    do: for(binding <- bindings, do: {:item, "config.yaml", "bindings", encode(binding)})

  defp build_change("workspace", %{"shared" => shared}),
    do:
      for(
        {agent, rule} <- Enum.sort(shared),
        do: {:entry, "config.yaml", @local["workspace"], agent, encode(rule)}
      )

  defp build_change(key, entries),
    do:
      for(
        {name, value} <- Enum.sort(entries),
        do: {:entry, "config.yaml", @local[key], name, encode(value)}
      )

  defp encode(value), do: Ymlr.Encode.to_s!(value) <> "\n"

  defp say_wrote(%{json?: true}, _wrote), do: :ok
  defp say_wrote(_cx, []), do: :ok

  defp say_wrote(cx, wrote),
    do: Context.puts(cx, "Added the pack's local settings to #{Enum.join(wrote, ", ")}.")

  defp reload(cx, wrote) do
    token = Restart.read_token(cx)

    with {:ok, answer} <- Context.call(cx, "deployment.reload", %{}) do
      for problem <- Map.get(answer, "problems", []),
          do: Context.puts(cx, [Owl.Data.tag("! ", :yellow), "The deployment ", problem])

      if Restart.restarts?(cx, wrote), do: Restart.await(cx, token), else: :ok
    end
  end

  defp show_installed(cx, preview, installed) do
    Context.show(cx, installed, fn _installed ->
      names = Enum.map_join(installed["agents"], ", ", & &1["name"])
      Context.puts(cx, "Installed #{preview["name"]}: #{names}.")

      kept = Enum.map(installed["kept"], &"#{&1["operation"]} #{&1["name"]}")
      unless kept == [], do: Context.puts(cx, "Kept what was there: #{Enum.join(kept, ", ")}.")
    end)
  end

  defp follow_first_ask(%{json?: true}, _preview, _installed), do: :ok

  defp follow_first_ask(cx, %{"first_ask" => %{"agent" => name}}, installed) do
    case Enum.find(installed["agents"], &(&1["name"] == name)) do
      %{"id" => id} -> Follow.reply(cx, agent: id, name: name)
      nil -> :ok
    end
  end

  defp follow_first_ask(_cx, _preview, _installed), do: :ok
end
