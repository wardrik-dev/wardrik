defmodule WardrikWeb.ComponentsTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest
  import WardrikWeb.Components

  doctest WardrikWeb.Components, only: [show_time: 3, write_full: 2]

  test "shows a time in the deployment's zone, with the day when it isn't today" do
    now = ~U[2026-12-24 20:00:00Z]
    zone = "America/Los_Angeles"

    assert %{short: "Yesterday 4:30 PM", zone: "PST"} =
             show_time("2026-12-24T00:30:00Z", zone, now)

    assert %{short: "Dec 3, 9:05 AM"} = show_time("2026-12-03T17:05:00Z", zone, now)

    assert %{short: "Jul 4, 2025, 9:05 AM", zone: "PDT"} =
             show_time("2025-07-04T16:05:00Z", zone, now)

    assert %{short: "8:00 PM", zone: "UTC"} = show_time("2026-12-24T20:00:00Z", "Etc/UTC", now)
  end

  test "asks for the phrase that a call needs before a person approves it" do
    challenge = %{"id" => "call_1", "reason" => "tool_challenge", "phrase" => "DO IT!"}
    html = render_component(&phrase/1, interrupt: challenge)

    assert html =~ ~r"Type <code>DO IT!</code>\s+to approve."
    assert html =~ ~s(name="phrase")
    assert html =~ "required"

    approval = %{"id" => "call_1", "reason" => "tool_approval"}
    refute render_component(&phrase/1, interrupt: approval) =~ "phrase"
  end

  test "marks a time with its zone, for the script to show to a reader in another zone" do
    html =
      render_component(&local_time/1,
        id: "t",
        at: "2026-12-24T18:48:00Z",
        zone: "America/Los_Angeles"
      )

    assert html =~ ~s(data-zone="America/Los_Angeles")
    assert html =~ ~s(phx-hook="LocalTime")
    assert html =~ ~s(<span class="zone"> PST</span>)
  end

  test "names the deployment and the signed-in person in the owner picker, with counts" do
    html =
      render_component(&owner_picker/1,
        owners: ["acme", "usr_1", "deployment", "globex"],
        owner: "acme",
        counts: %{"acme" => 2, "usr_1" => 0, "deployment" => 5},
        person: "usr_1"
      )

    options =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#owner-select option")
      |> Enum.map(&read_option/1)

    assert options == [
             {["acme"], "acme (2)"},
             {["usr_1"], "Me (0)"},
             {["deployment"], "Whole deployment (5)"},
             {["globex"], "globex"}
           ]
  end

  test "groups owners' items with the signed-in person first and the deployment last" do
    list = fn
      "nobody" -> {:error, "Not yours."}
      owner -> {:ok, [%{"name" => owner <> "-item"}]}
    end

    {sections, problems} =
      WardrikWeb.Owners.group(["deployment", "acme", "usr_1", "nobody"], list,
        person: "usr_1",
        names: %{"acme" => "Acme"}
      )

    assert Enum.map(sections, &{&1.owner, &1.name, &1.audience}) == [
             {"usr_1", "Me", "Only you"},
             {"acme", "Acme", "Everyone in Acme"},
             {"deployment", "Whole deployment", "Every agent in this deployment"}
           ]

    assert problems == ["nobody: Not yours."]
  end

  test "says what a waiting call waits on a person for, by why it waits" do
    say = fn reason, name ->
      interrupt = %{"reason" => reason, "name" => name}

      html = render_component(&WardrikWeb.Timeline.waiting_for/1, interrupt: interrupt)

      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.text()
    end

    assert say.("tool_approval", "github__create_issue") ==
             "your approval to use github/create_issue"

    assert say.("model_approval", nil) == "your approval to call the model"
    assert say.("ceiling_approval", nil) == "your approval to go over its budget"
    assert say.("in_doubt", "send_email") == "you to say whether to run send_email again"
  end

  test "says what an agent is doing" do
    tool = %{"name" => "github__create_issue"}

    for {event, text} <- [
          {%{"type" => "wardrik.run.interrupted", "interrupts" => [%{}]},
           "Waiting for approval of 1 tool call"},
          {%{"type" => "wardrik.run.interrupted", "interrupts" => [%{}, %{}]},
           "Waiting for approval of 2 tool calls"},
          {%{"type" => "wardrik.message.retrying", "attempt" => 2, "attempts" => 3},
           "Retrying the model call (attempt 2 of 3)"},
          {%{"type" => "wardrik.tool_call.retrying", "tool" => tool},
           "Retrying github__create_issue"},
          {%{"type" => "wardrik.tool_call.started", "tool" => tool},
           "Calling github__create_issue"},
          {%{"type" => "wardrik.tool_call.completed", "tool" => tool},
           "Finished github__create_issue"},
          {%{"type" => "wardrik.tool_call.denied", "tool" => tool},
           "github__create_issue was denied"},
          {%{"type" => "wardrik.step.started", "step" => %{"name" => "plan"}},
           "Running step plan"},
          {%{"type" => "wardrik.message.started"}, "Generating a response"},
          {%{"type" => "wardrik.run.resumed"}, "Resuming a run"},
          {%{"type" => "wardrik.run.started"}, "Starting a run"},
          {%{"type" => "wardrik.run.settled"}, "run.settled"}
        ],
        do: assert(doing_text(event) == text)
  end

  test "previews an event's data from its first values" do
    data = %{"b" => [1, true, nil], "a" => %{"text" => "hello", "empty" => ""}, "c" => "skip"}
    assert preview(data) == "hello · 1 · true"
    assert preview(data, except: "hello") == "1 · true · skip"
    assert preview(data, names: %{"hello" => "Greeting"}) == "Greeting · 1 · true"
  end

  test "formats numbers, costs, durations and times" do
    assert usd(nil) == "—"
    assert usd(0) == "$0"
    assert usd(0.004) == "$0.0040"
    assert usd(1.5) == "$1.50"
    assert micro_usd(nil) == "—"
    assert number(nil) == "—"
    assert number(1_234_567) == "1,234,567"
    assert tokens(nil) == "—"
    assert tokens(8400) == "8.4k"
    assert bytes(nil) == "—"
    assert bytes(512) == "512 B"
    assert bytes(1_843_200) == "1.8 MB"
    assert bytes(98_566_144) == "94 MB"
    assert bytes(5 * 1024 ** 5) == "5120 TB"
    assert took(850) == "850 ms"
    assert took(190_000) == "3m 10s"
    assert took(60_000) == "1m"
    assert took(590_400_000) == "6d 20h"

    now = ~U[2026-11-10 18:00:00Z]
    assert ago(nil, now) == "—"
    assert ago("not a time", now) == "not a time"
    assert ago("2026-11-10T17:59:58Z", now) == "just now"
    assert ago("2026-11-10T18:05:00Z", now) == "in 5m"
    assert ago("2026-11-10T17:59:30Z", now) == "30s ago"
    assert ago("2026-11-10T15:00:00Z", now) == "3h ago"
    assert ago("2026-11-08T18:00:00Z", now) == "2d ago"
  end

  defp read_option(option) do
    text =
      option
      |> LazyHTML.text()
      |> String.trim()

    {LazyHTML.attribute(option, "value"), text}
  end
end
