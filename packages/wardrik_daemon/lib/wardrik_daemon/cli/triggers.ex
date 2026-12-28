defmodule WardrikDaemon.CLI.Triggers do
  @moduledoc false

  alias WardrikDaemon.CLI.Clock
  alias WardrikDaemon.CLI.Command
  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.CLI.Table

  @group "Triggers"
  @fields [:every, :at, :timezone, :prompt, :prompt_file, :feed, :overlap, :history]

  @doc "Returns the commands on triggers."
  @spec commands() :: [Command.t()]
  def commands do
    [
      %Command{
        name: "trigger ls",
        group: @group,
        arguments: "AGENT",
        count: 1,
        summary: "an agent's triggers, and when each runs",
        run: &list/3
      },
      %Command{
        name: "trigger set",
        group: @group,
        arguments: "AGENT NAME",
        switches: [{:max_failures, :integer} | Enum.map(@fields, &{&1, :string})],
        count: 2,
        summary: "set one of an agent's triggers",
        details: [
          "--every takes a cron expression, such as \"0 9 * * 1-5\", or an interval, such as 30m, read in",
          "--timezone. --at TIME runs it once at that time, such as 2026-11-17T09:00, and then removes it. --prompt is what it asks, or --prompt-file a file of the agent's to follow.",
          "--feed watches an RSS or Atom feed. --overlap is skip, queue or settle.",
          "--max-failures pauses it after that many failed runs in a row.",
          "--history clear starts each run in a new conversation with no history; keep, the default, doesn't.",
          "An agent a file declares keeps its file's triggers on the next reload."
        ],
        run: &set/3
      },
      %Command{
        name: "trigger rm",
        group: @group,
        arguments: "AGENT NAME",
        count: 2,
        summary: "remove one of an agent's triggers",
        run: &remove/3
      },
      %Command{
        name: "trigger pause",
        group: @group,
        arguments: "AGENT NAME",
        count: 2,
        summary: "stop one of an agent's triggers from running, and keep it",
        details: ["A paused webhook trigger answers 503, so the service sends again later."],
        run: &pause/3
      },
      %Command{
        name: "trigger resume",
        group: @group,
        arguments: "AGENT NAME",
        count: 2,
        summary: "start a paused trigger again",
        details: [
          "It runs next at its first time after now. Runs it missed while paused don't run."
        ],
        run: &resume/3
      }
    ]
  end

  defp list([agent], _flags, cx) do
    with {:ok, id} <- Context.agent(cx, agent),
         {:ok, %{"definition" => definition} = read} <-
           Context.call(cx, "agent.definition", %{"agent" => id}) do
      triggers = Map.get(definition, "triggers", [])
      next = Map.get(read, "next_runs", %{})
      paused = Map.get(read, "paused", %{})

      rows =
        for trigger <- triggers,
            name = trigger["name"],
            do: [name, runs(trigger), next_run(next[name], paused[name]), asks(trigger)]

      Table.show(cx, %{"triggers" => triggers, "next_runs" => next, "paused" => paused},
        header: ["TRIGGER", "RUNS", "NEXT", "ASKS"],
        rows: rows,
        empty: "No triggers."
      )
    end
  end

  defp next_run(_next_at, %{"reason" => "failures"}), do: "paused after failures"
  defp next_run(_next_at, %{}), do: "paused"
  defp next_run(next_at, nil), do: Clock.from_now(next_at)

  defp runs(%{"every" => every, "timezone" => zone}), do: "every #{every} (#{zone})"
  defp runs(%{"every" => every}), do: "every #{every}"
  defp runs(%{"at" => at, "timezone" => zone}), do: "once at #{at} (#{zone})"
  defp runs(%{"at" => at}), do: "once at #{at}"
  defp runs(%{"webhook" => _webhook}), do: "on a webhook"
  defp runs(_trigger), do: ""

  defp asks(%{"prompt_file" => file}), do: "follows #{file}"

  defp asks(%{"prompt" => prompt}) when byte_size(prompt) > 60,
    do: String.slice(prompt, 0, 59) <> "…"

  defp asks(%{"prompt" => prompt}), do: prompt
  defp asks(_trigger), do: ""

  defp set([agent, name], flags, cx) do
    fields =
      for {key, value} <- flags,
          key in [:max_failures | @fields],
          into: %{},
          do: {Atom.to_string(key), value}

    with {:ok, id} <- Context.agent(cx, agent),
         input = Map.merge(fields, %{"agent" => id, "trigger" => name}),
         {:ok, answer} <- Context.call(cx, "agent.trigger_set", input),
         do: Context.report_done(cx, answer, "Set #{name}." <> next(answer))
  end

  defp next(%{"next_at" => next_at}), do: " It runs next at #{next_at}."
  defp next(_answer), do: ""

  defp remove([agent, name], _flags, cx) do
    with {:ok, id} <- Context.agent(cx, agent),
         {:ok, answer} <-
           Context.call(cx, "agent.trigger_remove", %{"agent" => id, "trigger" => name}),
         do: Context.report_done(cx, answer, "Removed #{name}.")
  end

  defp pause([agent, name], _flags, cx) do
    with {:ok, id} <- Context.agent(cx, agent),
         {:ok, answer} <-
           Context.call(cx, "agent.trigger_pause", %{"agent" => id, "trigger" => name}),
         do: Context.report_done(cx, answer, "Paused #{name}.")
  end

  defp resume([agent, name], _flags, cx) do
    with {:ok, id} <- Context.agent(cx, agent),
         {:ok, answer} <-
           Context.call(cx, "agent.trigger_resume", %{"agent" => id, "trigger" => name}),
         do: Context.report_done(cx, answer, "Resumed #{name}." <> next(answer))
  end
end
