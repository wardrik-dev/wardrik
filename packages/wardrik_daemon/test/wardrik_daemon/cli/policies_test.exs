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
    assert replayed =~ "0 would be decided the same."

    assert {0, json} = wardrik(context, ["policy", "replay", "triage", allowing, "--json"])

    assert %{"changed" => [%{"call_id" => "call_1", "replayed" => %{"effect" => "allow"}}]} =
             JSON.decode!(json)

    asking = write_edit(context, "careful.yml", "ask: [echo]\n")
    assert {0, same} = wardrik(context, ["policy", "replay", "triage", asking])
    assert same =~ "No recorded call would be decided differently."
    assert same =~ "1 would be decided the same."

    other = write_edit(context, "other.yaml", "allow: [echo]\n")

    assert failing(context, ["policy", "replay", "triage", other]) =~
             "The agent's definition doesn't name the policy other."

    broken = write_edit(context, "careful.yaml", "- echo\n")
    assert failing(context, ["policy", "replay", "triage", broken]) =~ "isn't a policy"
  end
end
