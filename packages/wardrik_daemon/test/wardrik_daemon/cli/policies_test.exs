defmodule WardrikDaemon.CLI.PoliciesTest do
  use WardrikDaemon.CLICase, async: true

  setup :start_daemon

  defp write_edit(context, name, text) do
    path = Path.join([context.root, "edits", name])
    dir = Path.dirname(path)
    File.mkdir_p!(dir)
    File.write!(path, text)
    path
  end

  test "replays an agent's recorded tool calls with an edited policy", context do
    answers(context, [calling("call_1", "echo", %{"text" => "hi"})])
    assert {0, _waiting} = wardrik(context, ["ask", "triage", "Echo hi"])

    allowing = write_edit(context, "careful.yaml", "allow: [echo]\n")
    assert {0, replayed} = wardrik(context, ["policy", "replay", "triage", allowing])
    assert replayed =~ ~r/^CALL\s+TOOL\s+WAS\s+NOW\s+BECAUSE/m
    assert replayed =~ ~r/^call_1\s+echo\s+ask\s+allow\s+echo$/m
    assert replayed =~ "0 calls would get the same decision."

    assert {0, json} = wardrik(context, ["policy", "replay", "triage", allowing, "--json"])

    assert %{"changed" => [%{"call_id" => "call_1", "replayed" => %{"effect" => "allow"}}]} =
             JSON.decode!(json)

    asking = write_edit(context, "careful.yml", "ask: [echo]\n")
    assert {0, same} = wardrik(context, ["policy", "replay", "triage", asking])
    assert same =~ "No past call would get a different decision."
    assert same =~ "1 call would get the same decision."

    other = write_edit(context, "other.yaml", "allow: [echo]\n")

    assert failing(context, ["policy", "replay", "triage", other]) =~
             "The agent's definition doesn't name the policy other."

    broken = write_edit(context, "careful.yaml", "- echo\n")
    assert failing(context, ["policy", "replay", "triage", broken]) =~ "isn't a policy"
  end

  test "saves, lists, checks and removes an org's policies, and keeps policies/ for its files",
       context do
    assert {0, listed} = wardrik(context, ["policy", "ls"])
    assert listed =~ ~r/^careful\s+deployment\s+policies\/careful\.yaml\s+triage$/m

    careful = write_edit(context, "careful.yaml", "allow: [echo]\n")
    refused = failing(context, ["policy", "save", careful])
    assert refused =~ "careful comes from the deployment's configuration"
    assert refused =~ "use a new name, such as careful-2"

    renamed = write_edit(context, "careful-2.yaml", "allow: [echo]\n")
    assert {0, "careful-2 can be saved.\n"} = wardrik(context, ["policy", "check", renamed])

    assert {0, "Saved careful-2 for acme. Agents use it with policy: careful-2.\n"} =
             wardrik(context, ["policy", "save", renamed])

    assert {0, listed} = wardrik(context, ["policy", "ls"])
    assert listed =~ ~r/^careful-2\s+acme\s+saved\s+—$/m

    broken = write_edit(context, "careful-3.yaml", "ask: echo\n")
    assert failing(context, ["policy", "check", broken]) =~ "The policy doesn't read"

    write(context, "agents/coder.md", """
    ---
    tools: [echo]
    policy: careful-2
    ---
    Code.
    """)

    assert {0, _reloaded} = wardrik(context, ["reload"])
    assert {0, shown} = wardrik(context, ["agent", "show", "coder"])
    assert shown =~ ~r/policy\s+careful-2/
    assert {0, listed} = wardrik(context, ["policy", "ls"])
    assert listed =~ ~r/^careful-2\s+acme\s+saved\s+coder$/m

    assert failing(context, ["policy", "rm", "careful-2"]) =~
             "coder uses careful-2. Change coder's definition to name another policy"

    coder = Path.join(context.env["WARDRIK_CONFIG_DIR"], "agents/coder.md")
    File.rm!(coder)
    assert {0, _reloaded} = wardrik(context, ["reload"])
    assert {0, "Removed careful-2.\n"} = wardrik(context, ["policy", "rm", "careful-2"])
  end
end
