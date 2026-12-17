defmodule WardrikDaemon.CLI.Files do
  @moduledoc false

  alias WardrikDaemon.CLI.Command
  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.CLI.FileSet

  @group "Files"

  @doc "Returns the commands on agents' files."
  @spec commands() :: [Command.t()]
  def commands do
    [
      %Command{
        name: "agent files ls",
        group: @group,
        arguments: "AGENT [GLOB]",
        count: {1, :any},
        summary: "an agent's files, newest first",
        details: ["GLOB, as skills/**, lists only the paths it matches."],
        run: &list/3
      },
      %Command{
        name: "agent files cat",
        group: @group,
        arguments: "AGENT PATH",
        count: 2,
        summary: "print one of an agent's files",
        run: &read/3
      },
      %Command{
        name: "agent files search",
        group: @group,
        arguments: "AGENT WORDS...",
        switches: [glob: :string, limit: :integer],
        count: {2, :any},
        summary: "find the agent's files that best answer some words, best first",
        details: [
          "Ranks its notes and digests by the words they share with WORDS, as search_memory does.",
          "--glob GLOB searches only the paths it matches. --limit N shows up to N, 5 unless set."
        ],
        run: &search/3
      },
      %Command{
        name: "agent files put",
        group: @group,
        arguments: "AGENT PATH [FILE]",
        count: {2, :any},
        summary: "write one of an agent's files",
        details: ["Reads FILE, or stdin without one or with -. Replaces any file at PATH."],
        run: &put/3
      },
      %Command{
        name: "agent files rm",
        group: @group,
        arguments: "AGENT PATH",
        count: 2,
        summary: "delete one of an agent's files",
        run: &remove/3
      },
      %Command{
        name: "agent files sync",
        group: @group,
        arguments: "AGENT DIR",
        switches: [to: :string, delete: :boolean],
        count: 2,
        summary: "write a directory's files into an agent's workspace",
        details: [
          "Writes each file whose content differs, under --to PREFIX if given.",
          "--delete also deletes the agent's files under PREFIX that DIR doesn't have.",
          "Files and directories whose names start with . are left out, and so are files that",
          "aren't text."
        ],
        run: &sync_files/3
      }
    ]
  end

  defp list([agent], flags, cx), do: list([agent, "**"], flags, cx)

  defp list([agent, glob], _flags, cx),
    do: with({:ok, set} <- workspace(cx, agent), do: FileSet.list(cx, set, glob))

  defp list(_args, _flags, cx),
    do: {:error, "Usage: #{cx.program} agent files ls AGENT [GLOB]"}

  defp search([agent | words], flags, cx),
    do: with({:ok, set} <- workspace(cx, agent), do: FileSet.search(cx, set, words, flags))

  defp read([agent, path], _flags, cx),
    do: with({:ok, set} <- workspace(cx, agent), do: FileSet.read(cx, set, path))

  defp put([agent, path], flags, cx), do: put([agent, path, "-"], flags, cx)

  defp put([agent, path, file], _flags, cx),
    do: with({:ok, set} <- workspace(cx, agent), do: FileSet.put(cx, set, path, file))

  defp put(_args, _flags, cx),
    do: {:error, "Usage: #{cx.program} agent files put AGENT PATH [FILE]"}

  defp remove([agent, path], _flags, cx),
    do: with({:ok, set} <- workspace(cx, agent), do: FileSet.remove(cx, set, path))

  defp sync_files([agent, dir], flags, cx),
    do: with({:ok, set} <- workspace(cx, agent), do: FileSet.sync(cx, set, dir, flags))

  defp workspace(cx, agent) do
    with {:ok, id} <- Context.agent(cx, agent) do
      {:ok,
       %FileSet{
         of: %{"agent" => id},
         list: "agent.files",
         read: "agent.file",
         search: "agent.memory_search",
         put: "agent.file_put",
         delete: "agent.file_delete"
       }}
    end
  end
end
