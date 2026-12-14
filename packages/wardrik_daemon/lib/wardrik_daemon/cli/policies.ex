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
        summary: "the policies an owner's agents can name: policies/ files, and those saved",
        run: &list/3
      },
      %Command{
        name: "policy check",
        group: @group,
        arguments: "FILE",
        switches: @owner,
        count: 1,
        summary: "whether policy save would save FILE, and if not, why",
        details: ["Saves nothing. Its exit status is 1 when it wouldn't save."],
        run: &check/3
      },
      %Command{
        name: "policy save",
        group: @group,
        arguments: "FILE",
        switches: @owner,
        count: 1,
        summary: "save the policy in FILE for an owner's agents, without a reload",
        details: [
          "Its name is the file's, as coding.yaml is coding. Agents use it with policy: coding,",
          "and those awake are held to each save from their next turn. A name in policies/",
          "changes only in its file."
        ],
        run: &save/3
      },
      %Command{
        name: "policy rm",
        group: @group,
        arguments: "NAME",
        switches: @owner,
        count: 1,
        summary: "remove a policy an owner saved",
        run: &remove/3
      },
      %Command{
        name: "policy replay",
        group: @group,
        arguments: "AGENT FILE",
        switches: [limit: :integer, conversation: :string],
        count: 2,
        summary: "what an edited policy would decide on an agent's recorded tool calls",
        details: [
          "FILE is the edited policy. Its name is the policy's, as policies/careful.yaml is careful,",
          "and the agent's definition names it. Nothing runs, and the judge's model isn't called:",
          "its recorded answers are reused. --limit replays that many of the newest calls, 500",
          "unless set. --conversation ID replays one conversation's calls."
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
      rows = for policy <- policies, do: [policy["name"], policy["owner"], from(policy)]

      Table.show(cx, %{"policies" => policies},
        header: ["POLICY", "OWNER", "FROM"],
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
      empty: "No recorded call would be decided differently."
    )

    Context.puts(cx, summarize(answer))
  end

  defp row(%{"call_id" => id, "tool" => tool, "decision" => was, "replayed" => now}),
    do: [id, tool, was["effect"], now["effect"], explain(now)]

  defp explain(%{"rule" => rule}), do: rule
  defp explain(%{"cause" => cause}), do: String.replace(cause, "_", " ")

  defp summarize(answer) do
    [
      "#{answer["unchanged"]} would be decided the same.",
      say_unanswered(answer["unanswered"]),
      say_skipped(answer["skipped"])
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n")
  end

  defp say_unanswered([]), do: nil

  defp say_unanswered(calls) do
    ids = Enum.map_join(calls, ", ", & &1["call_id"])
    "#{length(calls)} need a judge's answer the log doesn't have, as to a new question: #{ids}."
  end

  defp say_skipped(0), do: nil

  defp say_skipped(count),
    do: "#{count} were recorded by an earlier release without what they were decided on."
end
