defmodule WardrikDaemon.CLI.DecideTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureIO

  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.CLI.Decide
  alias WardrikDaemon.CLI.Terminal

  @cx %Context{dirs: nil, env: %{}, org: "acme", terminal: %Terminal{}, program: "wardrik"}

  test "gives the phrase in the command that approves a call that asks for one" do
    challenge = %{
      "id" => "call_1",
      "reason" => "tool_challenge",
      "message" => "Delete 4 contacts?",
      "phrase" => "DO IT!"
    }

    said = capture_io(fn -> Decide.hint(@cx, [challenge], "contacts") end)

    assert said =~ ~s(wardrik approval approve contacts call_1 --phrase "DO IT!")
    assert said =~ "wardrik approval deny contacts call_1\n"
    refute said =~ ~s(deny contacts call_1 --phrase)
  end

  test "gives no phrase for a call that asks for none" do
    approval = %{"id" => "call_1", "reason" => "tool_approval", "message" => "Run delete?"}

    said = capture_io(fn -> Decide.hint(@cx, [approval], "contacts") end)

    assert said =~ "wardrik approval approve contacts call_1\n"
    refute said =~ "--phrase"
  end
end
