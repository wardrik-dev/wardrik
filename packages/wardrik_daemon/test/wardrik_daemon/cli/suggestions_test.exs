defmodule WardrikDaemon.CLI.SuggestionsTest do
  use WardrikDaemon.CLICase, async: true

  setup :start_daemon

  defp suggest(context, name, title) do
    workflow = %{"jobs" => %{"say" => %{"steps" => [%{"agent" => "triage", "prompt" => "Hi."}]}}}
    step_input = %{"owner" => "acme", "name" => name, "workflow" => workflow}

    input = %{
      "owner" => "acme",
      "name" => name,
      "title" => title,
      "reason" => "38 of 96 emails were invoices.",
      "steps" => [%{"operation" => "workflows.put", "input" => step_input}]
    }

    assert {:ok, _suggestion} = Wardrik.run(context.admin, "suggestions.put", input)
  end

  test "lists, shows, accepts and declines suggestions", context do
    suggest(context, "invoice-total", "Total your invoices each week.")
    suggest(context, "digest", "Summarize your newsletters.")

    assert {0, listed} = wardrik(context, ["suggestion", "ls"])
    assert listed =~ ~r/^SUGGESTION\s+STATUS\s+TITLE$/m
    assert listed =~ ~r/^invoice-total\s+open\s+Total your invoices each week\.$/m

    assert {0, shown} = wardrik(context, ["suggestion", "show", "invoice-total"])
    assert shown =~ "38 of 96 emails were invoices."
    assert shown =~ "1. workflows.put invoice-total"
    assert shown =~ "Made by admin, open."

    assert {0, "Accepted invoice-total, and ran its steps.\n"} =
             wardrik(context, ["suggestion", "accept", "invoice-total"])

    assert {0, workflows} = wardrik(context, ["workflow", "ls", "--org", "acme"])
    assert workflows =~ ~r/^invoice-total\s+acme/m

    assert {0, "Declined digest.\n"} =
             wardrik(context, ["suggestion", "decline", "digest", "--note", "I read them."])

    assert {0, "No suggestions.\n"} = wardrik(context, ["suggestion", "ls"])
    assert {0, all} = wardrik(context, ["suggestion", "ls", "--all"])
    assert all =~ ~r/^digest\s+declined/m
    assert all =~ ~r/^invoice-total\s+accepted/m

    assert {0, noted} = wardrik(context, ["suggestion", "show", "digest"])
    assert noted =~ "Note: I read them."
  end

  test "accepting a suggestion creates the agent it suggests", context do
    create = %{
      "owner" => "acme",
      "name" => "morning-brief",
      "instructions" => "Each weekday morning, say what changed in the field."
    }

    input = %{
      "owner" => "acme",
      "name" => "first-worker",
      "title" => "A morning brief.",
      "reason" => "No worker runs yet.",
      "steps" => [%{"operation" => "agents.create", "input" => create}]
    }

    assert {:ok, _suggestion} = Wardrik.run(context.admin, "suggestions.put", input)

    wrong = put_in(input, ["steps", Access.at(0), "input"], %{"owner" => "acme"})

    assert {:error, refused} =
             Wardrik.run(context.admin, "suggestions.put", %{wrong | "name" => "x"})

    assert refused.message =~ "Step 1 (agents.create) doesn't read:"

    assert {0, _accepted} = wardrik(context, ["suggestion", "accept", "first-worker"])
    assert {0, listed} = wardrik(context, ["agent", "ls"])
    assert listed =~ ~r/^morning-brief\s/m
  end

  test "says that a step can't change an agent that doesn't exist, and runs nothing", context do
    define = %{"agent" => "morning-brief", "instructions" => "Say what changed in the field."}

    input = %{
      "owner" => "acme",
      "name" => "first-worker",
      "title" => "A morning brief.",
      "reason" => "No worker runs yet.",
      "steps" => [%{"operation" => "agent.define", "input" => define}]
    }

    assert {:ok, _suggestion} = Wardrik.run(context.admin, "suggestions.put", input)

    accept = %{"owner" => "acme", "name" => "first-worker"}
    assert {:error, refused} = Wardrik.run(context.admin, "suggestions.accept", accept)
    assert refused.type == :not_found
    assert refused.message =~ "Step 1 (agent.define) can't run: There's no agent morning-brief."

    assert {:ok, %{"status" => "open"}} = Wardrik.run(context.admin, "suggestions.get", accept)
  end
end
