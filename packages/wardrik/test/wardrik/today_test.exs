defmodule Wardrik.TodayTest do
  use ExUnit.Case, async: true

  test "names the day and the zone where the agent works, not the time" do
    assert Wardrik.Today.describe("America/Los_Angeles", ~U[2026-12-25 02:00:00Z]) ==
             "Today is Thursday, December 24, 2026, in the America/Los_Angeles time zone (PST)."

    assert Wardrik.Today.describe("Etc/UTC", ~U[2026-12-25 02:00:00Z]) ==
             "Today is Friday, December 25, 2026, in the Etc/UTC time zone (UTC)."
  end
end
