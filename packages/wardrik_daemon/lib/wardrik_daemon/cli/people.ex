defmodule WardrikDaemon.CLI.People do
  @moduledoc false

  alias WardrikDaemon.CLI.Command
  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.CLI.PrivateFile
  alias WardrikDaemon.Client
  alias WardrikDaemon.Doctor

  @nouns %{
    "agents" => "agent",
    "conversations" => "conversation",
    "installations" => "chat installation",
    "knowledge" => "knowledge file",
    "owned" => "saved setting",
    "runs" => "workflow run",
    "secrets" => "secret",
    "shared" => "shared conversation",
    "suggestions" => "suggestion",
    "tokens" => "token"
  }

  @doc "Returns the commands that export and erase a person's data."
  @spec commands() :: [Command.t()]
  def commands do
    [
      %Command{
        name: "person export",
        group: "People",
        arguments: "PERSON",
        switches: [output: :string],
        aliases: [o: :output],
        count: 1,
        summary: "write everything the deployment holds about a person, one JSON object per line",
        details: [
          "wardrik person export shop-customers/@cust_42 -o cust_42.ndjson",
          "PERSON is a person in an org, such as acme/@ana. Without -o, it writes to standard output.",
          "The export has their agents, conversations, files, knowledge and runs, the names and",
          "kinds of their secrets but never their values, and the audit entries where they acted.",
          "Its last line is {\"end\": true}; an export without it isn't whole."
        ],
        run: &export/3
      },
      %Command{
        name: "person erase",
        group: "People",
        arguments: "PERSON",
        count: 1,
        summary: "delete everything the deployment holds about a person, at once",
        details: [
          "wardrik person erase shop-customers/@cust_42",
          "It revokes their tokens, forgets their agents and their private conversations on other",
          "agents, and deletes their secrets, connections, saved settings, knowledge and runs.",
          "It says what it kept and why: an agent a file declares, and the shared conversations",
          "they started. Run it again to check: it removes nothing more."
        ],
        run: &erase/3
      }
    ]
  end

  defp export([person], %{output: path}, cx) do
    partial = path <> ".partial"

    with {:ok, file} <- PrivateFile.open_new(partial),
         :ok <- write_export(cx, person, &(:ok = IO.binwrite(file, &1))),
         :ok <- File.close(file),
         :ok <- File.rename(partial, path) do
      Context.report_done(
        cx,
        nil,
        "Saved everything the deployment holds about #{person} to #{path}."
      )
    end
  end

  defp export([person], _flags, cx), do: write_export(cx, person, &IO.binwrite/1)

  defp write_export(cx, person, write) do
    with {:ok, client} <- Context.client(cx),
         :ok <- Client.export_data(client, person, write) do
      :ok
    else
      {:error, _type, why} -> {:error, why}
      {:error, why} -> {:error, why}
    end
  end

  defp erase([person], _flags, cx) do
    with {:ok, answer} <- Context.call(cx, "person.erase", %{"owner" => person}),
         do: Context.show(cx, answer, &show_erasure(cx, &1))
  end

  defp show_erasure(cx, %{"person" => person, "removed" => removed, "kept" => kept}) do
    counts =
      removed
      |> Enum.reject(fn {_kind, count} -> count == 0 end)
      |> Enum.sort()
      |> Enum.map_join(", ", &describe_count/1)

    Context.puts(cx, "Erased #{person}: #{describe_counts(counts)}.")
    Enum.each(kept, &Context.puts(cx, "Kept #{&1["what"]}. #{&1["reason"]}"))
  end

  defp describe_counts(""), do: "nothing was left"
  defp describe_counts(counts), do: counts

  defp describe_count({kind, count}) do
    case Map.fetch(@nouns, kind) do
      {:ok, noun} -> Doctor.pluralize(count, noun)
      :error -> "#{count} #{kind}"
    end
  end
end
