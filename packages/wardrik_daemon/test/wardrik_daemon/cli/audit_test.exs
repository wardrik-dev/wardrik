defmodule WardrikDaemon.CLI.AuditTest do
  use WardrikDaemon.CLICase, async: true

  setup :start_daemon

  test "lists the newest changes first, a page at a time", context do
    for name <- ~w(one two three), do: write(context, "agents/#{name}.md", "Reply.\n")
    assert {0, _reloaded} = wardrik(context, ["reload"])

    assert {0, newest} = wardrik(context, ~w(audit --limit 2))
    assert [_all, older] = Regex.run(~r/Older changes: wardrik (.+)/, newest)

    first = list_sequences(context, ~w(audit --limit 2))
    rest = list_sequences(context, String.split(older))
    all = list_sequences(context, ["audit"])

    assert [_newest, _second] = first
    assert Enum.take(all, 4) == first ++ rest
    assert all == Enum.sort(all, :desc)

    assert {0, printed} = wardrik(context, ["audit"])
    refute printed =~ "Older changes"
    assert printed =~ "agents/three"
    refute printed =~ "agt_"
    assert printed =~ "via declaration:agents/three.md"
  end

  defp list_sequences(context, argv) do
    assert {0, json} = wardrik(context, argv ++ ["--json"])
    %{"events" => events} = Jason.decode!(json)
    Enum.map(events, & &1["sequence"])
  end
end
