defmodule Wardrik.Workspace.Tools do
  @moduledoc """
  The seven file tools.

  [Agent files](files.md) shows an agent that uses them.

  | Tool | Arguments | Answers |
  | --- | --- | --- |
  | `read_file` | `path`, `offset`, `limit` | Numbered lines, at most 2,000 or 128 KB, and the version |
  | `write_file` | `path`, `content`, `version`, `append` | The new version |
  | `edit_file` | `path`, `old`, `new`, `all` | How many places changed |
  | `list_files` | `pattern` (a glob) | Paths, newest first, at most 500 |
  | `search_files` | `pattern` (a regex), `glob`, `context` | Matching lines, at most 200 |
  | `search_memory` | `query` (plain words), `glob`, `limit` | The files that best answer it, each with its best passage, at most 20. See `Wardrik.Workspace.Search` |
  | `delete_file` | `path` | Whether the file was there |

    * `write_file` needs the version read to replace a file, unless it appends.
    * `edit_file` needs `old` to appear once, unless `all` is true.
    * Files are at most 4 MiB.
    * A failed tool answers `%{ok: false, error: %{code: ..., message: ...}}`.
    * Each call's resource is its path or glob, for policies like `write_file(notes/*)`.
  """

  alias Wardrik.Tool
  alias Wardrik.Workspace.Reads
  alias Wardrik.Workspace.Spec
  alias Wardrik.Workspace.Writes

  @doc "Returns the file tools over `spec`."
  @spec build(Spec.t()) :: [Tool.t()]
  def build(%Spec{} = spec) do
    reading = [read_only: true, idempotent: true]

    [
      tool(
        "read_file",
        read_file(),
        open_and_run(spec, &Reads.read_file/2),
        reading
      ),
      tool("write_file", write_file(), open_and_write(spec, &Writes.write_file/3), []),
      tool("edit_file", edit_file(), open_and_write(spec, &Writes.edit_file/3), []),
      tool(
        "list_files",
        list_files(),
        open_and_run(spec, &Reads.list_files/2),
        reading
      ),
      tool(
        "search_files",
        search_files(),
        open_and_run(spec, &Reads.search_files/2),
        reading
      ),
      tool(
        "search_memory",
        search_memory(),
        open_and_run(spec, &Reads.search_memory/2),
        reading
      ),
      tool("delete_file", delete_file(), open_and_run(spec, &Writes.delete_file/2),
        idempotent: true
      )
    ]
  end

  defp open_and_run(spec, run) do
    fn args, context ->
      opened = Spec.open(spec, context)
      run.(opened, args)
    end
  end

  defp open_and_write(spec, write) do
    fn args, context ->
      opened = Spec.open(spec, context)
      write.(opened, args, context)
    end
  end

  defp tool(name, {description, schema}, run, annotations) do
    Tool.new!(
      name: name,
      description: description,
      schema: schema,
      run: run,
      annotations: Keyword.put(annotations, :resources, &resources(name, &1))
    )
  end

  defp resources("list_files", arguments), do: [Map.get(arguments, "pattern") || "**"]

  defp resources(name, arguments) when name in ["search_files", "search_memory"],
    do: [Map.get(arguments, "glob") || "**"]

  defp resources(_name, %{"path" => path}) when is_binary(path), do: [path]
  defp resources(_name, _arguments), do: []

  @path [
    type: :string,
    required: true,
    doc: "The file, relative to the workspace, such as notes/today.md"
  ]

  defp read_file do
    {"Read a file in your workspace. Answers its lines numbered from 1, and its version, which write_file needs to replace it. Reads at most 2000 lines at a time: pass offset and limit for more. Files shared with you are under shared/<name>/.",
     [
       path: @path,
       offset: [type: :pos_integer, doc: "The first line to read, 1 unless given"],
       limit: [type: :pos_integer, doc: "How many lines to read, at most 2000"]
     ]}
  end

  defp write_file do
    {"Write a file in your workspace, creating it or replacing it whole. To replace a file that's there, pass the version read_file gave you; if it changed since, read it again. With append, add content to its end instead, creating it if it's missing, with no version: use it for logs and lists. Folders need no creating.",
     [
       path: @path,
       content: [
         type: :string,
         required: true,
         doc: "What the file holds, or what to add to its end"
       ],
       version: [type: :string, doc: "The version read_file gave, to replace a file that's there"],
       append: [type: :boolean, doc: "Add content to the end, in place of replacing the file"]
     ]}
  end

  defp edit_file do
    {"Replace text in a file in your workspace: old must appear exactly once, unless all is true, which replaces each place it appears. Prefer it to writing a whole file again.",
     [
       path: @path,
       old: [
         type: :string,
         required: true,
         doc: "The exact text to replace, copied from the file"
       ],
       new: [type: :string, required: true, doc: "What replaces it"],
       all: [type: :boolean, doc: "Replace each place it appears, not exactly one"]
     ]}
  end

  defp list_files do
    {"List the files in your workspace whose paths match a glob, newest first: ** for every file, notes/*.md for the Markdown files in notes, shared/team/** for a tree shared with you. Shows each file's size, when it was written and who wrote it.",
     [pattern: [type: :string, doc: "A glob: * within a folder, ** across them. ** unless given"]]}
  end

  defp search_files do
    {"Find the lines in your workspace's files that a regular expression matches, in the files a glob matches where one is given. Answers each with its path and line number, and the lines around it where context is given.",
     [
       pattern: [type: :string, required: true, doc: "A regular expression"],
       glob: [type: :string, doc: "Search only the files whose paths match this glob"],
       context: [
         type: :non_neg_integer,
         doc: "How many lines before and after each match to show, at most 5"
       ]
     ]}
  end

  # Its arguments are agent.memory_search's, less the agent: the tool searches its own.
  defp search_memory do
    %{"properties" => properties, "required" => required} =
      WardrikProtocol.operation("agent.memory_search").input

    {"Search your memory: find the files in your workspace that best answer a question in plain words, such as your notes and the digests of past conversations under digests/. Answers the best files first, each with its best passage, its line and when it was written. Any word of the query counts, so add the words a file might use: pumpkin squash autumn loaf. Use search_files to find exact text.",
     %{
       "type" => "object",
       "properties" => Map.delete(properties, "agent"),
       "required" => List.delete(required, "agent")
     }}
  end

  defp delete_file,
    do: {"Delete a file in your workspace. Says whether it was there.", [path: @path]}

  @doc "Returns a tool's failure answer, with `code` and `message`."
  @spec build_failure(atom(), String.t()) :: {:ok, map()}
  def build_failure(code, message),
    do: {:ok, %{ok: false, error: %{code: code, message: message}}}
end
