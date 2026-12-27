defmodule Wardrik.ReasonTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Wardrik.Reason

  doctest Wardrik.Reason

  defmodule Waiting do
    defstruct [:message]
  end

  test "a reason that carries its words is shown them" do
    assert Reason.message(%Waiting{message: "Pay $1,200?"}) == "Pay $1,200?"
    assert Reason.message(%{error: "No such file."}) == "No such file."
    assert Reason.message({:shutdown, "The server closed."}) == "The server closed."
  end

  test "an exit or a crash is shown its exception's message" do
    assert Reason.message({:exit, :econnrefused}) == "connection refused"
    assert Reason.message({%RuntimeError{message: "boom"}, []}) == "boom"

    assert Reason.message({{:error, :econnrefused}, {GenServer, :call, [:c, :ready, 5000]}}) ==
             "connection refused"
  end

  test "a move that failed says why, in words" do
    held = {self(), nil}

    assert Reason.message({:already_started, held}) ==
             "Another process still holds its name. Try again in a moment."

    assert Reason.message({:shutdown_call_failed, {:noproc, {GenServer, :call, []}}}) ==
             "It stopped before it could be asked to stop. Try again in a moment."

    assert Reason.message({:rehome_reservation_lost, %{}}) ==
             "Another node started it again first. Try again in a moment."

    assert Reason.message({:erpc, :noconnection}) ==
             "The other node couldn't be reached. Try again in a moment."

    assert Reason.message({:badrpc, :nodedown}) ==
             "The other node couldn't be reached. Try again in a moment."

    assert Reason.message({:badrpc, {:EXIT, {%RuntimeError{}, []}}}) ==
             "It crashed on the other node. Try again in a moment."
  end

  test "an HTTP status is shown as one" do
    assert Reason.message({:http, 503}) == "HTTP 503"

    assert Reason.message({:http, 404, "https://x.test/a"}) ==
             "https://x.test/a answered HTTP 404"
  end

  test "a reason with no words is never printed, and is logged" do
    log =
      capture_log(fn ->
        for reason <- [%URI{host: "x.test"}, {"x", 1}, [1], nil, true, self()] do
          message = Reason.message(reason)

          assert message =~ "unknown reason"
          refute message =~ "%"
          refute message =~ "{"
        end
      end)

    assert log =~ "%URI{"
  end

  test "a reason with no words gets a key, which the log and telemetry carry too" do
    test = self()
    handler = "reason-#{inspect(test)}"

    :telemetry.attach(
      handler,
      [:wardrik, :reason, :unknown],
      fn _event, _measurements, metadata, _config -> send(test, {:unknown, metadata}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    log = capture_log(fn -> send(test, {:message, Reason.message({"x", 1})}) end)

    assert_received {:message, message}
    assert [key] = Regex.run(~r/fail_[a-z2-7]{15}/, message)

    assert message ==
             "It failed for an unknown reason. Its details are kept as #{key} for an hour."

    assert_received {:unknown, %{key: ^key, reason: {"x", 1}}}
    assert log =~ "(#{key}): {\"x\", 1}"
  end
end
