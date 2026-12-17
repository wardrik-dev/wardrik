defmodule WardrikDaemon.CLI.Knowledge do
  @moduledoc false

  alias WardrikDaemon.CLI.Command
  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.CLI.FileSet

  @group "Knowledge"
  @owner [org: :string, user: :string]

  @doc "Returns the commands on the knowledge owners share with their agents."
  @spec commands() :: [Command.t()]
  def commands do
    [
      %Command{
        name: "knowledge ls",
        group: @group,
        arguments: "[GLOB]",
        switches: @owner,
        count: {0, :any},
        summary: "the files an owner shares with their agents",
        run: &list/3
      },
      %Command{
        name: "knowledge cat",
        group: @group,
        arguments: "PATH",
        switches: @owner,
        count: 1,
        summary: "print a shared file",
        run: &read/3
      },
      %Command{
        name: "knowledge search",
        group: @group,
        arguments: "WORDS...",
        switches: [glob: :string, limit: :integer] ++ @owner,
        count: {1, :any},
        summary: "find the shared files that best answer some words, best first",
        details: [
          "--glob GLOB searches only the paths it matches. --limit N shows up to N, 5 unless set."
        ],
        run: &search/3
      },
      %Command{
        name: "knowledge put",
        group: @group,
        arguments: "PATH [FILE]",
        switches: @owner,
        count: {1, :any},
        summary: "share a file with an owner's agents",
        details: [
          "Reads FILE, or stdin without one or with -. Replaces any file at PATH.",
          "Agents read AGENTS.md before every turn, and search the other files."
        ],
        run: &put/3
      },
      %Command{
        name: "knowledge rm",
        group: @group,
        arguments: "PATH",
        switches: @owner,
        count: 1,
        summary: "delete a shared file",
        run: &remove/3
      },
      %Command{
        name: "knowledge sync",
        group: @group,
        arguments: "DIR",
        switches: [to: :string, delete: :boolean] ++ @owner,
        count: 1,
        summary: "share a directory's files with an owner's agents",
        details: [
          "Writes each file whose content differs, under --to PREFIX if given.",
          "--delete also deletes the shared files under PREFIX that DIR doesn't have.",
          "Files and directories whose names start with . are left out, and so are files that",
          "aren't text."
        ],
        run: &sync_files/3
      }
    ]
  end

  defp list([], flags, cx), do: list(["**"], flags, cx)
  defp list([glob], flags, cx), do: FileSet.list(cx, knowledge(cx, flags), glob)
  defp list(_args, _flags, cx), do: {:error, "Usage: #{cx.program} knowledge ls [GLOB]"}

  defp read([path], flags, cx), do: FileSet.read(cx, knowledge(cx, flags), path)

  defp search(words, flags, cx), do: FileSet.search(cx, knowledge(cx, flags), words, flags)

  defp put([path], flags, cx), do: put([path, "-"], flags, cx)
  defp put([path, file], flags, cx), do: FileSet.put(cx, knowledge(cx, flags), path, file)
  defp put(_args, _flags, cx), do: {:error, "Usage: #{cx.program} knowledge put PATH [FILE]"}

  defp remove([path], flags, cx), do: FileSet.remove(cx, knowledge(cx, flags), path)

  defp sync_files([dir], flags, cx), do: FileSet.sync(cx, knowledge(cx, flags), dir, flags)

  defp knowledge(cx, flags) do
    %FileSet{
      of: %{"owner" => Context.owner(cx, flags, cx.org)},
      list: "knowledge.list",
      read: "knowledge.read",
      search: "knowledge.search",
      put: "knowledge.put",
      delete: "knowledge.delete"
    }
  end
end
