defmodule WardrikDaemon.CLI.Suggestions do
  @moduledoc false

  alias WardrikDaemon.CLI.Command
  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.CLI.Table

  @group "Suggestions"
  @owner [org: :string, user: :string]

  @doc "Returns the commands on suggestions."
  @spec commands() :: [Command.t()]
  def commands do
    [
      %Command{
        name: "suggestion ls",
        group: @group,
        switches: @owner ++ [all: :boolean],
        summary:
          "list the open suggestions that agents made to your org, or with --all, every one",
        run: &list/3
      },
      %Command{
        name: "suggestion show",
        group: @group,
        arguments: "NAME",
        switches: @owner,
        count: 1,
        summary: "show a suggestion: why it would help, and the steps that accepting it runs",
        run: &show/3
      },
      %Command{
        name: "suggestion accept",
        group: @group,
        arguments: "NAME",
        switches: @owner,
        count: 1,
        summary: "accept a suggestion, and run its steps as you",
        details: [
          "No step runs unless you may run every step. If a step fails, the steps before it stay",
          "done, and the suggestion is marked failed with the reason."
        ],
        run: &accept/3
      },
      %Command{
        name: "suggestion decline",
        group: @group,
        arguments: "NAME",
        switches: @owner ++ [note: :string],
        count: 1,
        summary: "decline a suggestion; a --note tells agents why",
        details: ["No agent can make a suggestion with the same name again."],
        run: &decline/3
      }
    ]
  end

  defp list([], flags, cx) do
    input = filter_open(%{"owner" => owner(cx, flags)}, flags)

    with {:ok, answer} <- Context.call(cx, "suggestions.list", input) do
      rows =
        for suggestion <- answer["suggestions"],
            do: [suggestion["name"], suggestion["status"], suggestion["title"]]

      Table.show(cx, answer,
        header: ["SUGGESTION", "STATUS", "TITLE"],
        rows: rows,
        empty: "No suggestions."
      )
    end
  end

  defp filter_open(input, %{all: true}), do: input
  defp filter_open(input, _flags), do: Map.put(input, "status", "open")

  defp show([name], flags, cx) do
    input = %{"owner" => owner(cx, flags), "name" => name}

    with {:ok, suggestion} <- Context.call(cx, "suggestions.get", input) do
      names = Context.names(cx)

      said =
        suggestion
        |> describe(names)
        |> Enum.join("\n")

      Context.report_done(cx, suggestion, said)
    end
  end

  defp describe(suggestion, names) do
    maker = name_maker(names, suggestion["made_by"])

    steps =
      suggestion["steps"]
      |> Enum.with_index(1)
      |> Enum.map(fn {step, index} ->
        "  #{index}. #{step["operation"]} #{step["input"]["name"]}"
      end)

    note = if suggestion["note"], do: ["Note: #{suggestion["note"]}"], else: []

    [
      suggestion["title"],
      "",
      suggestion["reason"],
      "",
      "Made by #{maker}, #{suggestion["status"]}.",
      "Accepting it runs:"
    ] ++ steps ++ note
  end

  defp name_maker(names, id) when is_map_key(names, id), do: names[id]["shown"]
  defp name_maker(_names, id), do: id

  defp accept([name], flags, cx) do
    input = %{"owner" => owner(cx, flags), "name" => name}

    with {:ok, suggestion} <- Context.call(cx, "suggestions.accept", input) do
      said = say_accepted(suggestion)
      Context.report_done(cx, suggestion, said)
    end
  end

  defp say_accepted(%{"status" => "accepted", "name" => name}),
    do: "Accepted #{name}, and ran its steps."

  defp say_accepted(%{"name" => name, "note" => note}), do: "Accepted #{name}. #{note}"

  defp decline([name], flags, cx) do
    input = put_note(%{"owner" => owner(cx, flags), "name" => name}, flags)

    with {:ok, suggestion} <- Context.call(cx, "suggestions.decline", input),
         do: Context.report_done(cx, suggestion, "Declined #{name}.")
  end

  defp put_note(input, %{note: note}), do: Map.put(input, "note", note)
  defp put_note(input, _flags), do: input

  defp owner(cx, flags), do: Context.owner(cx, flags, cx.org)
end
