defmodule WardrikDaemon.OpenTelemetry.LogsTest do
  use ExUnit.Case, async: true

  alias WardrikDaemon.OpenTelemetry.Logs

  test "names a raised exception's type, message and stack trace" do
    {exception, stacktrace} =
      try do
        raise ArgumentError, "no such agent"
      rescue
        exception -> {exception, __STACKTRACE__}
      end

    meta = add_exception({exception, stacktrace})

    assert meta[:"exception.type"] == "ArgumentError"
    assert meta[:"exception.message"] == "no such agent"
    assert meta[:"exception.stacktrace"] =~ "logs_test.exs"
    refute Map.has_key?(meta, :crash_reason)
  end

  test "names a throw and an exit" do
    thrown = add_exception({{:nocatch, :done}, []})
    exited = add_exception({:killed, []})

    assert thrown[:"exception.type"] == "throw"
    assert thrown[:"exception.message"] == ":done"
    assert exited[:"exception.type"] == "exit"
    assert exited[:"exception.message"] == "killed"
  end

  test "leaves a log event without a crash as it is" do
    event = %{level: :info, msg: {:string, "started"}, meta: %{time: 1}}

    assert Logs.add_exception(event, []) == event
  end

  defp add_exception(reason) do
    reason
    |> crash()
    |> Logs.add_exception([])
    |> Map.fetch!(:meta)
  end

  defp crash(reason),
    do: %{level: :error, msg: {:string, "crashed"}, meta: %{time: 1, crash_reason: reason}}
end
