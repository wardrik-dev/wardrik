defmodule WardrikDaemon.CLI.Policies do
  @moduledoc false

  alias WardrikDaemon.CLI.Command
  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.CLI.Table

  @group "Policies"
  @owner [org: :string, user: :string]

  @doc "Returns the commands on policies."
  @spec commands() :: [Command.t()]
  def commands do
    [
      %Command{
        name: "policy ls",
        group: @group,
        switches: @owner,
        summary: "list the policies in policies/ and the policies your org saved",
        run: &list/3
      },
      %Command{
        name: "policy check",
        group: @group,
        arguments: "FILE",
        switches: @owner,
        count: 1,
        summary: "check the policy in FILE without saving it",
        details: ["If policy save would fail, prints why and exits with status 1."],
        run: &check/3
      },
      %Command{
        name: "policy save",
        group: @group,
        arguments: "FILE",
        switches: @owner,
        count: 1,
        summary: "save the policy in FILE, without a reload",
        details: [
          "The file name sets the policy name: coding.yaml holds the policy coding. An agent uses",
          "it when its definition sets policy: coding. Running agents apply each saved version",
          "from their next turn. A file in policies/ can't be replaced this way."
        ],
        run: &save/3
      },
      %Command{
        name: "policy rm",
        group: @group,
        arguments: "NAME",
        switches: @owner,
        count: 1,
        summary: "remove a saved policy",
        run: &remove/3
      },
      %Command{
        name: "policy replay",
        group: @group,
        arguments: "AGENT FILE",
        switches: [limit: :integer, conversation: :string],
        count: 2,
        summary: "show which past tool calls an edited policy would decide differently",
        details: [
          "FILE holds the edited policy. The file name sets the policy name: careful.yaml holds",
          "the policy careful, which the agent's definition must name. No tools run, and the",
          "judge's model isn't called; replay reuses the judge's recorded answers. --limit sets",
          "how many of the newest calls to replay, 500 by default. --conversation ID replays one",
          "conversation's calls."
        ],
        run: &replay/3
      }
    ]
  end

  defp list([], flags, cx) do
    owner = owner(cx, flags)

    with {:ok, %{"policies" => own}} <- Context.call(cx, "policies.list", %{"owner" => owner}),
         {:ok, deployment} <- list_deployment(cx, owner) do
      policies = deployment ++ own

      rows =
        for policy <- policies,
            do: [policy["name"], policy["owner"], from(policy), list_users(policy)]

      Table.show(cx, %{"policies" => policies},
        header: ["POLICY", "OWNER", "FROM", "USED BY"],
        rows: rows,
        empty: "No policies."
      )
    end
  end

  defp list_deployment(_cx, "deployment"), do: {:ok, []}

  defp list_deployment(cx, _owner) do
    with {:ok, %{"policies" => policies}} <-
           Context.call(cx, "policies.list", %{"owner" => "deployment"}),
         do: {:ok, Enum.filter(policies, &(&1["source"] == "config"))}
  end

  defp list_users(%{"agents" => []}), do: "—"
  defp list_users(%{"agents" => agents}), do: Enum.map_join(agents, ", ", & &1["name"])

  defp from(%{"source" => "config", "name" => name}), do: "policies/#{name}.yaml"
  defp from(_saved), do: "saved"

  defp check([file], flags, cx) do
    with {:ok, input} <- read_input(cx, file, flags),
         {:ok, answer} <- Context.call(cx, "policies.check", input) do
      report_check(cx, answer, input["name"])
    end
  end

  defp report_check(cx, %{"valid" => true} = answer, name),
    do: Context.report_done(cx, answer, "#{name} can be saved.")

  defp report_check(_cx, %{"problem" => problem}, _name), do: {:error, problem}

  defp save([file], flags, cx) do
    with {:ok, input} <- read_input(cx, file, flags),
         {:ok, answer} <- Context.call(cx, "policies.put", input) do
      %{"name" => name, "owner" => owner} = input
      said = "Saved #{name} for #{owner}. Agents use it with policy: #{name}."
      Context.report_done(cx, answer, said)
    end
  end

  defp remove([name], flags, cx) do
    input = %{"owner" => owner(cx, flags), "name" => name}

    with {:ok, answer} <- Context.call(cx, "policies.remove", input),
         do: Context.report_done(cx, answer, "Removed #{name}.")
  end

  defp read_input(cx, file, flags) do
    with {:ok, policy} <- read_policy(file),
         do: {:ok, %{"owner" => owner(cx, flags), "name" => name(file), "policy" => policy}}
  end

  defp owner(cx, flags), do: Context.owner(cx, flags, cx.org)

  defp replay([agent, file], flags, cx) do
    with {:ok, id} <- Context.agent(cx, agent),
         {:ok, policy} <- read_policy(file),
         input = build_input(id, file, policy, flags),
         {:ok, answer} <- Context.call(cx, "agent.policy_replay", input) do
      Context.show(cx, answer, &print(cx, &1))
    end
  end

  defp build_input(id, file, policy, flags) do
    %{"agent" => id, "name" => name(file), "policy" => policy}
    |> Context.put("limit", flags[:limit])
    |> Context.conversation(flags)
  end

  defp read_policy(file) do
    case YamlElixir.read_from_file(file) do
      {:ok, %{} = fields} -> {:ok, fields}
      {:ok, _other} -> {:error, "#{file} isn't a policy: a policy file is a YAML map."}
      {:error, error} -> {:error, "#{file} isn't YAML: #{Exception.message(error)}"}
    end
  end

  defp name(file) do
    file
    |> Path.basename()
    |> Path.rootname()
  end

  defp print(cx, %{"changed" => changed} = answer) do
    rows = Enum.map(changed, &row/1)

    Table.print(cx,
      header: ["CALL", "TOOL", "WAS", "NOW", "BECAUSE"],
      rows: rows,
      empty: "No past call would get a different decision."
    )

    Context.puts(cx, summarize(answer))
  end

  defp row(%{"call_id" => id, "tool" => tool, "decision" => was, "replayed" => now}),
    do: [id, tool, was["effect"], now["effect"], explain(now)]

  defp explain(%{"rule" => rule}), do: rule
  defp explain(%{"cause" => cause}), do: String.replace(cause, "_", " ")

  defp summarize(answer) do
    [
      say_unchanged(answer["unchanged"]),
      say_unanswered(answer["unanswered"]),
      say_skipped(answer["skipped"])
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n")
  end

  defp say_unchanged(1), do: "1 call would get the same decision."
  defp say_unchanged(count), do: "#{count} calls would get the same decision."

  defp say_unanswered([]), do: nil

  defp say_unanswered(calls) do
    ids = Enum.map_join(calls, ", ", & &1["call_id"])

    "These calls need a judge answer that the log doesn't have, such as for a new question: #{ids}."
  end

  defp say_skipped(0), do: nil

  defp say_skipped(count),
    do:
      "Not replayed: #{count} calls recorded by an older release, which didn't record arguments."
end
