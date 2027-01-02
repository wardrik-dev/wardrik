defmodule WardrikDaemon.CLI.PacksTest do
  use WardrikDaemon.CLICase, async: true

  alias WardrikDaemon.CLI.Packs

  @moduletag shutdown_timeout: 5_000

  @moduletag :capture_log

  setup :start_daemon

  @pack %{
    "pack.yaml" => """
    name: notes
    version: 0.1.0
    summary: Keeps notes on what you work on.
    wardrik: 0.1.16

    inputs:
      - name: work
        ask: What do you work on?
        example: A shop.

    needs:
      secrets:
        - name: NOTES_KEY
          for: api_key
          ask: A key for the notes service.
      accounts:
        mail:
          about: The mail the agent reads.
          app: gmail
          server: {gated: [SEND_*], except: [DELETE_ALL]}

    first_ask:
      agent: notes
      message: Introduce yourself.
    """,
    "agents/notes.md" => """
    ---
    description: Keeps notes.
    tools: [mail/*, files]
    policy: notes
    triggers:
      - {name: weekly, every: "0 9 * * 1", timezone: "{{timezone}}", prompt: Review the notes.}
    ---
    You keep notes on {{work}}.
    """,
    "policies/notes.yaml" => """
    allow: [write_file(*)]
    deny: {delete_file: Notes are kept.}
    default: {read_only: allow, else: ask}
    budget: {tokens: 1000, per: day}
    """,
    "files/notes/NOTES.md" => "# Notes\n",
    "workflows/digest.yaml" => """
    on:
      schedule:
        - {cron: "0 18 * * 5", timezone: "{{timezone}}"}
    jobs:
      digest:
        steps:
          - {agent: notes, prompt: Sum up the week's notes.}
      announce:
        needs: digest
        steps:
          - {agent: notes, prompt: Say that the digest is ready.}
    """
  }

  defp write_pack(context, files) do
    folder = Path.join(context.root, "packs/notes")

    for {path, text} <- files do
      file = Path.join(folder, path)

      file
      |> Path.dirname()
      |> File.mkdir_p!()

      File.write!(file, text)
    end

    folder
  end

  test "installs a pack from a folder, then shows the answer to its first message", context do
    folder = write_pack(context, @pack)
    keyed = Map.put(context.env, "NOTES_KEY", "nk-1")

    assert {0, _output} =
             wardrik(context, ~w(server save mail_work --url http://127.0.0.1:1/mail))

    message =
      failing(%{context | env: keyed}, ["pack", "install", folder, "--set", "work=a shop"])

    assert message =~ "Give --yes to install without a terminal"

    answers(context, [answer("I keep your notes.")])

    argv =
      ["pack", "install", folder, "--yes", "--prefix", "my-"] ++
        [
          "--set",
          "work=a shop",
          "--set",
          "accounts.mail=mail_work",
          "--set",
          "timezone=Europe/Berlin"
        ]

    assert {0, output} = wardrik(%{context | env: keyed}, argv)
    assert output =~ "notes 0.1.0"
    assert output =~ "my-notes"
    assert output =~ "runs without asking  write_file(*)"
    assert output =~ "is refused           delete_file"
    assert output =~ "accounts  mail (gmail)"
    assert output =~ ~r/my-digest +digest, announce +by hand, every 0 18 \* \* 5/
    assert output =~ "NOTES_KEY is set here, so it's sealed in the vault for the pack."
    assert output =~ "Installed notes: my-notes."
    assert output =~ "I keep your notes."
    refute output =~ "nk-1"

    assert {0, shown} = wardrik(context, ~w(trigger ls my-notes --json))
    assert shown =~ "Europe/Berlin"

    assert {0, workflows} = wardrik(context, ~w(workflow ls --org acme))
    assert workflows =~ "my-digest"

    assert {0, listed} = wardrik(context, ~w(server ls --json))
    assert listed =~ ~s("except":["DELETE_ALL"])

    assert failing(%{context | env: keyed}, argv) =~ "These names are taken: agents: my-notes"
  end

  test "asks at a terminal, not showing a secret as it's typed", context do
    folder = write_pack(context, @pack)
    typing = put_in(context.env["WARDRIK_INPUT"], "1")

    assert {0, _output} =
             wardrik(context, ~w(server save mail --url http://127.0.0.1:1/mail))

    answers(context, [answer("Noted.")])

    assert {0, output} = wardrik(typing, ["pack", "install", folder], "y\na shop\nnk-typed\n\n")
    assert output =~ "What do you work on? (A shop.)"
    assert output =~ "NOTES_KEY, not shown as you type:"
    assert output =~ "Which server? (mail)"
    assert output =~ "Installed notes: notes."
    refute output =~ "nk-typed"
  end

  test "adds a pack's local settings to config.yaml, and restarts the daemon first", context do
    files =
      @pack
      |> Map.update!("pack.yaml", fn yaml ->
        yaml
        |> String.replace(~r/  accounts:\n(    .*\n|      .*\n)*/, "")
        |> String.replace("needs:\n", """
        needs:
          local:
            roles:
              notes-reader: {rules: [{verbs: [read], kinds: [agent]}]}
            bindings:
              - {org: acme, role: notes-reader, subjects: [agent:notes]}
            workspace:
              shared:
                agent:notes: {read: [agent:triage]}
        """)
      end)
      |> Map.update!("agents/notes.md", &String.replace(&1, "mail/*, ", ""))

    folder = write_pack(context, files)
    keyed = Map.put(context.env, "NOTES_KEY", "nk-1")
    answers(context, [answer("Ready.")])

    assert {0, output} =
             wardrik(%{context | env: keyed}, [
               "pack",
               "install",
               folder,
               "--yes",
               "--set",
               "work=a shop"
             ])

    assert output =~ "Added the pack's local settings to"
    assert output =~ "Installed notes: notes."
    assert output =~ "Ready."

    {:ok, config} =
      context.env["WARDRIK_CONFIG_DIR"]
      |> Path.join("config.yaml")
      |> YamlElixir.read_from_file()

    assert config["roles"]["notes-reader"] == %{
             "rules" => [%{"kinds" => ["agent"], "verbs" => ["read"]}]
           }

    assert [%{"role" => "notes-reader", "subjects" => ["agent:notes"]}] = config["bindings"]
    assert config["workspace"]["shared"]["agent:notes"] == %{"read" => ["agent:triage"]}
  end

  test "says what it can't add itself, and refuses a name that isn't a pack's", context do
    files =
      Map.update!(
        @pack,
        "pack.yaml",
        &String.replace(&1, "needs:\n", "needs:\n  local:\n    harnesses: [claude]\n")
      )

    folder = write_pack(context, files)
    argv = ["pack", "install", folder, "--yes", "--set", "work=a", "--set", "accounts.mail=x"]
    keyed = Map.put(context.env, "NOTES_KEY", "nk-1")

    assert failing(%{context | env: keyed}, argv) =~ "servers: x"

    assert failing(context, ~w(pack install Not_A_Pack)) =~ "isn't a pack's name"
    assert failing(context, ~w(pack install ./nowhere)) =~ "There's no folder at"
  end

  test "picks a pack's files out of the repository's tarball" do
    tarball =
      tarball([
        {"packs-main/notes/pack.yaml", "name: notes\n"},
        {"packs-main/other/pack.yaml", "x"}
      ])

    assert {:ok, %{"pack.yaml" => "name: notes\n"}} = Packs.select_pack(tarball, "notes")
    assert {:error, message} = Packs.select_pack(tarball, "gone")
    assert message =~ "There's no pack gone in https://github.com/wardrik-dev/packs."
  end

  defp tarball(entries) do
    path =
      Path.join(
        System.tmp_dir!(),
        "packs-#{System.pid()}_#{System.unique_integer([:positive])}.tar.gz"
      )

    files = for {name, text} <- entries, do: {String.to_charlist(name), text}

    :ok =
      path
      |> String.to_charlist()
      |> :erl_tar.create(files, [:compressed])

    on_exit(fn -> File.rm(path) end)
    File.read!(path)
  end
end
