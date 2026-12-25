defmodule WardrikDaemon.CLI.FailuresTest do
  use WardrikDaemon.CLICase, async: true

  import ExUnit.CaptureLog

  setup :start_daemon

  test "prints a failure by the key its message gave, and says when there's none", context do
    capture_log(fn ->
      send(self(), {:message, Wardrik.Reason.message({:gone, "token=t0ken"})})
    end)

    assert_received {:message, message}
    [key] = Regex.run(~r/fail_[a-z2-7]{15}/, message)

    assert {0, printed} = wardrik(context, ["failure", key])
    assert printed =~ "It failed at "
    assert printed =~ ":gone"

    assert failing(context, ~w(failure fail_aaaaaaaaaaaaaaa)) =~ "There's no failure"
  end
end
