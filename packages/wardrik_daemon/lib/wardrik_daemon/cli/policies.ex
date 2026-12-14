defmodule WardrikDaemon.CLI.Policies do
  @moduledoc false

  alias WardrikDaemon.CLI.Command
  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.CLI.Table

  @group "Policies"

  @doc "Returns the commands on policies."
  @spec commands() :: [Command.t()]
  def commands do
    [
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
