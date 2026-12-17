defmodule WardrikDaemon.CLI.FileSet do
  @moduledoc """
  What the CLI does to a set of files that the API serves: an agent's workspace, or an owner's
  knowledge.

      set = %FileSet{
        of: %{"owner" => "acme"},
        list: "knowledge.list",
        read: "knowledge.read",
        search: "knowledge.search",
        put: "knowledge.put",
        delete: "knowledge.delete"
      }

      FileSet.list(cx, set, "**")

  ## Fields

    * `:of` - the input that names whose files they are.
    * `:list`, `:read`, `:search`, `:put`, `:delete` - the operations on them.
  """

  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.CLI.Table

  @enforce_keys [:of, :list, :read, :search, :put, :delete]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{
          of: map(),
          list: String.t(),
          read: String.t(),
          search: String.t(),
          put: String.t(),
          delete: String.t()
        }

  @doc "Shows the files that `glob` matches."
  @spec list(Context.t(), t(), String.t()) :: term()
  def list(cx, set, glob) do
    with {:ok, %{"files" => files} = answer} <- call(cx, set, :list, %{"glob" => glob}) do
      Table.show(cx, answer,
        header: ["PATH", "BYTES", "BY", "WRITTEN"],
        rows: Enum.map(files, &[&1["path"], &1["bytes"], &1["by"], &1["at"]]),
        empty: "No files."
      )
    end
  end

  @doc "Shows the files that best answer `words`, best first. `flags` may have `:glob` and `:limit`."
  @spec search(Context.t(), t(), [String.t()], map()) :: term()
  def search(cx, set, words, flags) do
    fields = %{"query" => Enum.join(words, " "), "glob" => flags[:glob], "limit" => flags[:limit]}
    input = Map.reject(fields, fn {_key, value} -> is_nil(value) end)

    with {:ok, %{"hits" => hits} = answer} <- call(cx, set, :search, input) do
      Table.show(cx, answer,
        header: ["PATH", "LINE", "WRITTEN", "PASSAGE"],
        rows: Enum.map(hits, &[&1["path"], &1["line"], &1["at"], first_line(&1["excerpt"])]),
        empty: "Nothing matches."
      )
    end
  end

  defp first_line(excerpt) do
    line = hd(String.split(excerpt, "\n", parts: 2))
    if String.length(line) > 60, do: String.slice(line, 0, 59) <> "…", else: line
  end

  @doc "Prints the file at `path`."
  @spec read(Context.t(), t(), String.t()) :: term()
  def read(cx, set, path) do
    with {:ok, answer} <- call(cx, set, :read, %{"path" => path}),
         do: Context.show(cx, answer, &IO.write(&1["content"]))
  end

  @doc "Writes the local file `from`, or stdin for `-`, at `path`."
  @spec put(Context.t(), t(), String.t(), String.t()) :: term()
  def put(cx, set, path, from) do
    with {:ok, content} <- content(from),
         {:ok, answer} <- write(cx, set, path, content),
         do: Context.report_done(cx, answer, "Wrote #{path}.")
  end

  defp content("-"), do: text(IO.read(:stdio, :eof), "stdin")
  defp content(file), do: text(File.read(file), file)

  defp text(:eof, _from), do: {:ok, ""}
  defp text(read, from) when is_binary(read), do: text({:ok, read}, from)

  defp text({:ok, content}, from) do
    if String.valid?(content), do: {:ok, content}, else: {:error, "#{from} isn't text."}
  end

  defp text({:error, reason}, from),
    do: {:error, "#{from} can't be read: #{:file.format_error(reason)}."}

  @doc "Deletes the file at `path`."
  @spec remove(Context.t(), t(), String.t()) :: term()
  def remove(cx, set, path) do
    with {:ok, answer} <- delete(cx, set, path),
         do: Context.report_done(cx, answer, "Deleted #{path}.")
  end

  @doc """
  Writes the files in `dir` that differ, under `flags`' `:to`. With `:delete`, also deletes the
  files there that `dir` doesn't have.
  """
  @spec sync(Context.t(), t(), String.t(), map()) :: term()
  def sync(cx, set, dir, flags) do
    prefix =
      flags
      |> Map.get(:to, "")
      |> String.trim("/")

    with :ok <- directory(dir),
         {:ok, %{"files" => there}} <- call(cx, set, :list, %{"glob" => join(prefix, "**")}) do
      {local, skipped} = local(dir, prefix)
      there = Map.new(there, &{&1["path"], &1})

      {kept, changed} =
        local
        |> Map.keys()
        |> Enum.sort()
        |> Enum.split_with(&same?(cx, set, there[&1], local[&1]))

      with {:ok, written} <- each(changed, &write(cx, set, &1, local[&1])),
           {:ok, deleted} <- each(deleting(there, local, flags[:delete]), &delete(cx, set, &1)) do
        answer = %{
          "written" => written,
          "kept" => kept,
          "deleted" => deleted,
          "skipped" => skipped
        }

        Context.show(cx, answer, &say(cx, &1))
      end
    end
  end

  defp write(cx, set, path, content),
    do: call(cx, set, :put, %{"path" => path, "content" => content})

  defp delete(cx, set, path), do: call(cx, set, :delete, %{"path" => path})

  defp call(cx, set, operation, input),
    do: Context.call(cx, Map.fetch!(set, operation), Map.merge(input, set.of))

  defp directory(dir) do
    if File.dir?(dir), do: :ok, else: {:error, "#{dir} isn't a directory."}
  end

  # The directory's files by their paths in the set, and those that aren't text.
  defp local(dir, prefix) do
    {text, skipped} =
      dir
      |> walk("")
      |> Enum.sort()
      |> Enum.map(fn relative ->
        path = Path.join(dir, relative)
        {relative, File.read!(path)}
      end)
      |> Enum.split_with(fn {_relative, content} -> String.valid?(content) end)

    {Map.new(text, fn {relative, content} -> {join(prefix, relative), content} end),
     Enum.map(skipped, &elem(&1, 0))}
  end

  defp walk(dir, relative) do
    dir
    |> Path.join(relative)
    |> File.ls!()
    |> Enum.reject(&String.starts_with?(&1, "."))
    |> Enum.flat_map(fn name ->
      inner = join(relative, name)
      path = Path.join(dir, inner)
      if File.dir?(path), do: walk(dir, inner), else: [inner]
    end)
  end

  defp join("", name), do: name
  defp join(folder, name), do: folder <> "/" <> name

  # Runs `run` on each path until one fails.
  defp each(paths, run) do
    ran =
      Enum.reduce_while(paths, {:ok, []}, fn path, {:ok, done} ->
        case run.(path) do
          {:ok, _answer} -> {:cont, {:ok, [path | done]}}
          {:error, why} -> {:halt, {:error, "#{path}: #{why}"}}
        end
      end)

    with {:ok, done} <- ran, do: {:ok, Enum.reverse(done)}
  end

  # A file of another size differs. One of the same size is read to compare.
  defp same?(_cx, _set, nil, _content), do: false

  defp same?(_cx, _set, %{"bytes" => bytes}, content) when bytes != byte_size(content),
    do: false

  defp same?(cx, set, %{"path" => path}, content),
    do:
      match?(
        {:ok, %{"content" => ^content}},
        call(cx, set, :read, %{"path" => path})
      )

  defp deleting(_there, _local, nil), do: []

  defp deleting(there, local, true) do
    there
    |> Map.keys()
    |> Enum.reject(&Map.has_key?(local, &1))
    |> Enum.sort()
  end

  defp say(cx, answer) do
    counts =
      "Wrote #{length(answer["written"])}, kept #{length(answer["kept"])}" <>
        if(answer["deleted"] == [], do: ".", else: ", deleted #{length(answer["deleted"])}.")

    Context.puts(cx, counts)
    for path <- answer["skipped"], do: Context.puts(cx, "Left out #{path}: it isn't text.")
  end
end
