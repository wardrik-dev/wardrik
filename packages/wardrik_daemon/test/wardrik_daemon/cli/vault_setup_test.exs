defmodule WardrikDaemon.CLI.VaultSetupTest do
  use WardrikDaemon.CLICase, async: true

  alias WardrikDaemon.Dirs
  alias WardrikDaemon.RequiredSecrets
  alias WardrikDaemon.RequiredSecrets.Hints
  alias WardrikDaemon.RequiredSecrets.Secret

  setup :start_daemon

  # Written once the daemon runs: it reads config.yaml as it starts, and these name secrets
  # nothing holds yet.
  setup context do
    config =
      context
      |> config_path("config.yaml")
      |> File.read!()

    write(context, "config.yaml", """
    #{config}
    mcp:
      github: {url: "https://example.com/mcp", headers: {Authorization: "Bearer ${GITHUB_TOKEN}"}}
    oauth:
      providers:
        linear: {issuer: "https://linear.app", client_id: abc, client_secret: "${LINEAR_SECRET}"}
    """)

    write(context, "agents/scout.md", """
    ---
    model: anthropic:claude-sonnet-4-5
    tools: [web_search]
    compaction: {model: "groq:llama-3.1-8b-instant"}
    notify: {to: [ops], judge: {question: Would they want this now?}}
    ---
    You scout.
    """)

    write(context, "policies/judged.yaml", """
    judge: {model: "openai:gpt-5", questions: [{question: Is this risky?, ask: 0.5}]}
    budget: {usd: 1.00}
    """)

    :ok
  end

  test "lists what the deployment needs, with what it's for and where to get it", context do
    dirs = Dirs.new(context.env)

    secrets =
      dirs
      |> RequiredSecrets.list()
      |> Map.new(&{&1.name, &1})

    assert %Secret{purpose: "header", uses: ["config.yaml's mcp.github.headers.Authorization"]} =
             secrets["GITHUB_TOKEN"]

    assert secrets["GITHUB_TOKEN"].link == nil
    refute Map.has_key?(secrets, "SPRITES_TOKEN")
    assert %Secret{purpose: "client_secret"} = secrets["LINEAR_SECRET"]

    assert %Secret{purpose: "api_key", uses: ["agent scout, anthropic:claude-sonnet-4-5"]} =
             secrets["ANTHROPIC_API_KEY"]

    assert %Secret{uses: ["policy judged's judge, openai:gpt-5"]} = secrets["OPENAI_API_KEY"]

    assert %Secret{uses: ["agent scout's compaction, groq:llama-3.1-8b-instant"]} =
             secrets["GROQ_API_KEY"]

    # The test model is served by models.endpoints, so the default model needs no key.
    assert %Secret{
             uses: ["agent scout's notify judge, typesafe:jev-latest"],
             link: "https://console.typesafe.ai/keys"
           } =
             secrets["TYPESAFE_API_KEY"]

    zai = %Secret{name: "ZAI_CODING_PLAN_API_KEY", purpose: "api_key", uses: [], ask: "A key."}
    assert Hints.describe(zai).link == "https://z.ai/manage-apikey/apikey-list"

    assert %Secret{uses: ["agent scout's web_search"], link: "https://brave.com/search/api/"} =
             secrets["BRAVE_API_KEY"]
  end

  test "lists what's missing without asking, and leaves out what's held", context do
    assert {0, _sealed} = wardrik(context, ~w(vault put OPENAI_API_KEY --for api_key), "sk-1\n")
    write(context, "env", "LINEAR_SECRET=lin\n")

    assert {0, output} = wardrik(context, ~w(vault setup --check))
    assert output =~ "BRAVE_API_KEY, for api_key"
    assert output =~ "  Get one at https://brave.com/search/api/"
    assert output =~ "  Needed by agent scout's web_search."
    assert output =~ "Seal them with wardrik vault setup."
    refute output =~ "OPENAI_API_KEY"
    refute output =~ "LINEAR_SECRET"

    assert {0, json} = wardrik(context, ~w(vault setup --check --json))
    assert %{"missing" => missing} = JSON.decode!(json)
    assert "GITHUB_TOKEN" in Enum.map(missing, & &1["name"])
  end

  test "seals what's set here and what's typed, and skips what isn't", context do
    typing = put_in(context.env["WARDRIK_INPUT"], "1")
    here = %{typing | env: Map.put(typing.env, "BRAVE_API_KEY", "brave-here")}

    # GITHUB_TOKEN, LINEAR_SECRET, then the Anthropic, Groq, TypeSafe and OpenAI keys, in order.
    assert {0, output} = wardrik(here, ~w(vault setup), "ghp-typed\n\nsk-ant\n\n\n\n")
    assert output =~ "GITHUB_TOKEN, not shown as you type, or Enter to skip:"
    refute output =~ "ghp-typed"
    assert output =~ "Sealed GITHUB_TOKEN."
    assert output =~ "BRAVE_API_KEY is set here, so it's sealed in the vault for the daemon."
    assert output =~ "The daemon reads config.yaml's secrets as it starts. Restart it."
    assert output =~ "Skipped LINEAR_SECRET, GROQ_API_KEY, TYPESAFE_API_KEY, OPENAI_API_KEY."

    assert {0, held} = wardrik(context, ~w(vault ls))
    assert held =~ ~r/GITHUB_TOKEN\s+header/
    assert held =~ ~r/BRAVE_API_KEY\s+api_key/
    assert held =~ ~r/ANTHROPIC_API_KEY\s+api_key/

    assert {0, output} = wardrik(context, ~w(vault setup --check))
    refute output =~ "GITHUB_TOKEN"
    assert output =~ "LINEAR_SECRET"
  end

  test "lists a Brave key for an agent whose tools name the assistant's set", context do
    dirs = Dirs.new(context.env)

    write(context, "agents/scout.md", """
    ---
    model: anthropic:claude-sonnet-4-5
    tools: [assistant]
    ---
    You scout.
    """)

    assert dirs
           |> RequiredSecrets.list()
           |> Enum.any?(&(&1.name == "BRAVE_API_KEY"))

    write(
      context,
      "agents/scout.md",
      "---\nmodel: anthropic:claude-sonnet-4-5\n---\nYou scout.\n"
    )

    refute dirs
           |> RequiredSecrets.list()
           |> Enum.any?(&(&1.name == "BRAVE_API_KEY"))
  end

  test "lists a Sprites token when config.yaml names computers and gives none", context do
    dirs = Dirs.new(context.env)
    write(context, "config.yaml", "computers: {app: {image: node}}\n")
    secrets = RequiredSecrets.list(dirs)

    assert %Secret{purpose: "api_key", link: "https://" <> _rest} =
             Enum.find(secrets, &(&1.name == "SPRITES_TOKEN"))

    write(context, "config.yaml", "sprites: {token: t}\ncomputers: {app: {image: node}}\n")
    secrets = RequiredSecrets.list(dirs)
    refute Enum.any?(secrets, &(&1.name == "SPRITES_TOKEN"))

    write(context, "config.yaml", "kubernetes: {}\ncomputers: {app: {image: node}}\n")
    secrets = RequiredSecrets.list(dirs)
    refute Enum.any?(secrets, &(&1.name == "SPRITES_TOKEN"))
  end

  test "lists the login of each registry that sprites names", context do
    dirs = Dirs.new(context.env)

    write(
      context,
      "config.yaml",
      "sprites: {token: t, registries: {ghcr.io: GHCR_LOGIN}}\ncomputers: {app: {image: node}}\n"
    )

    assert %Secret{purpose: "api_key", uses: ["computers' images from ghcr.io"]} =
             dirs
             |> RequiredSecrets.list()
             |> Enum.find(&(&1.name == "GHCR_LOGIN"))
  end

  test "says when nothing is missing", context do
    context
    |> config_path("agents/scout.md")
    |> File.rm!()

    context
    |> config_path("policies/judged.yaml")
    |> File.rm!()

    write(context, "env", "GITHUB_TOKEN=a\nLINEAR_SECRET=b\n")

    assert {0, "The vault holds every secret the deployment needs.\n"} =
             wardrik(context, ~w(vault setup))
  end

  test "seals the secrets an env file sets that the deployment needs, or every one", context do
    file = Path.join(context.root, "old.env")
    File.write!(file, "GITHUB_TOKEN=ghp_1\nexport BRAVE_API_KEY=b\nPORT=4000\n")

    assert {0, output} = wardrik(context, ["vault", "import", file])
    assert output =~ "Sealed BRAVE_API_KEY, GITHUB_TOKEN. Remove them from #{file}"

    assert {0, held} = wardrik(context, ~w(vault ls))
    assert held =~ ~r/GITHUB_TOKEN\s+header/
    refute held =~ "PORT"

    assert {0, _output} =
             wardrik(context, ["vault", "import", file, "--all", "--for", "signing_secret"])

    assert {0, held} = wardrik(context, ~w(vault ls))
    assert held =~ ~r/PORT\s+signing_secret/
    assert held =~ ~r/GITHUB_TOKEN\s+header/

    File.write!(file, "PORT=4000\n")

    assert failing(context, ["vault", "import", file]) =~
             "sets none of the secrets the deployment needs"

    assert failing(context, ["vault", "import", file, "--all", "--for", "nope"]) =~
             "--for is api_key"

    assert failing(context, ["vault", "import", file <> ".gone"]) =~ "There's no file at"
  end

  defp config_path(context, name), do: Path.join(context.env["WARDRIK_CONFIG_DIR"], name)
end
