defmodule WardrikDaemon.Setup do
  @moduledoc """
  The steps `wardrik init` takes after it writes its first files, and the changes they make.

  Each step is a `WardrikDaemon.Setup.Step`. It reads the machine and answers changes, and
  `apply/2` makes them. A change is one of:

    * `{:write, path, text}` - writes a file in the config directory, unless one is there.
    * `{:entry, path, section, name, text}` - adds `name`, holding the YAML `text`, under
      `section` of a YAML file in the config directory, unless `name` is there. `section` is a
      top-level key, or keys joined with dots, such as `workspace.shared`. A section written on
      one line, such as `harnesses: {}`, takes no entry: `apply/2` says to add it by hand.
    * `{:item, path, section, text}` - adds the YAML `text` as an item of the list under the
      top-level `section`, unless an equal item is there. A list written on one line, such as
      `bindings: []`, takes no item: `apply/2` says to add it by hand.
    * `{:section, path, key, text}` - sets the top-level `key` of a YAML file in the config
      directory to the YAML `text`. It replaces what `key` holds, if anything, written on one line
      or on several.
    * `{:command, command, why}` - a command for a person to run. Setup never runs one: it
      changes Wardrik's directories alone.
  """

  alias WardrikDaemon.Dirs
  alias WardrikDaemon.Setup.Choice
  alias WardrikDaemon.Setup.Machine
  alias WardrikDaemon.Setup.Question

  @type change() ::
          {:write, Path.t(), String.t()}
          | {:entry, Path.t(), String.t(), String.t(), String.t()}
          | {:item, Path.t(), String.t(), String.t()}
          | {:section, Path.t(), String.t(), String.t()}
          | {:command, String.t(), String.t()}

  @typedoc "What `apply/2` did with a change."
  @type done() :: {:wrote | :kept, Path.t()} | {:command, String.t(), String.t()}

  @typedoc "A question a step asks: yes or no, or one answer out of several."
  @type question() :: Question.t() | Choice.t()

  @typedoc "Answers a question, or says why it can't."
  @type answer() :: (question() -> {:ok, term()} | {:error, String.t()})

  @steps [WardrikDaemon.Setup.ClaudeCode, WardrikDaemon.Setup.MCPClients]

  @doc "Returns the steps `wardrik init` takes, in order."
  @spec steps() :: [module()]
  def steps, do: @steps

  @doc """
  Returns the changes `steps` answer on `machine`, with `answer` answering their questions, and
  the key of each question asked.
  """
  @spec plan([module()], Machine.t(), answer()) ::
          {:ok, [change()], [String.t()]} | {:error, String.t()}
  def plan(steps, %Machine{} = machine, answer) do
    with {:ok, planned} <- handle_plan(steps, machine, answer) do
      planned = Enum.reverse(planned)
      {:ok, Enum.flat_map(planned, &elem(&1, 0)), Enum.flat_map(planned, &elem(&1, 1))}
    end
  end

  defp handle_plan(steps, machine, answer) do
    Enum.reduce_while(steps, {:ok, []}, fn step, {:ok, planned} ->
      found = step.detect(machine)

      case answer(step.questions(found), answer) do
        {:ok, answers} ->
          {:cont, {:ok, [{step.plan(found, answers), Map.keys(answers)} | planned]}}

        error ->
          {:halt, error}
      end
    end)
  end

  defp answer(questions, answer) do
    Enum.reduce_while(questions, {:ok, %{}}, fn question, {:ok, answers} ->
      case answer.(question) do
        {:ok, value} -> {:cont, {:ok, Map.put(answers, question.key, value)}}
        error -> {:halt, error}
      end
    end)
  end

  @doc "Makes `changes` in `dirs`. Returns what each did, or why one can't be made."
  @spec apply([change()], Dirs.t()) :: {:ok, [done()]} | {:error, String.t()}
  def apply(changes, %Dirs{} = dirs) do
    with {:ok, done} <- make(changes, dirs, []), do: {:ok, Enum.reverse(done)}
  end

  defp make([], _dirs, done), do: {:ok, done}

  defp make([change | changes], dirs, done) do
    case make(change, dirs) do
      {:error, _why} = error -> error
      made -> make(changes, dirs, [made | done])
    end
  end

  defp make({:write, name, text}, dirs) do
    path = config(dirs, name)

    if File.exists?(path) do
      {:kept, path}
    else
      path
      |> Path.dirname()
      |> File.mkdir_p!()

      File.write!(path, text)
      {:wrote, path}
    end
  end

  defp make({:entry, name, section, key, text}, dirs) do
    path = config(dirs, name)
    written = File.read!(path)
    {:ok, read} = YamlElixir.read_from_string(written)
    keys = String.split(section, ".")
    entry = "#{key}:\n" <> indent(text)

    case read_section(read, keys) do
      %{^key => _entry} -> {:kept, path}
      _section -> write_change(path, insert_entry(written, keys, entry, 0), section, entry)
    end
  end

  defp make({:item, name, section, text}, dirs) do
    path = config(dirs, name)
    written = File.read!(path)
    {:ok, read} = YamlElixir.read_from_string(written)
    {:ok, item} = YamlElixir.read_from_string(text)
    items = read_section(read, [section])

    lines =
      text
      |> String.trim_trailing()
      |> String.split("\n")

    if item in List.wrap(items),
      do: {:kept, path},
      else: write_change(path, insert_item(written, section, lines), section, list_item(lines, 0))
  end

  defp make({:section, name, key, text}, dirs) do
    path = config(dirs, name)
    section = key <> ":\n" <> indent(text)

    path
    |> File.read!()
    |> String.split(~r/(?<=\n)/)
    |> replace_section(key, section)
    |> then(&File.write!(path, &1))

    {:wrote, path}
  end

  defp make({:command, command, why}, _dirs), do: {:command, command, why}

  defp write_change(path, {:ok, text}, _section, _entry) do
    File.write!(path, text)
    {:wrote, path}
  end

  defp write_change(path, :one_line, section, entry),
    do:
      {:error,
       "#{path} writes #{section} on one line. Add this under it by hand:\n\n" <>
         indent(entry)}

  defp replace_section(lines, key, section) do
    header = ~r/^#{Regex.escape(key)}:/
    {before, rest} = Enum.split_while(lines, &(not Regex.match?(header, &1)))

    case rest do
      [] ->
        text = Enum.join(before)
        text <> finish(text) <> "\n" <> section

      [_header | after_header] ->
        {block, tail} = Enum.split_while(after_header, &continues_block?/1)

        blank =
          block
          |> Enum.reverse()
          |> Enum.take_while(&(String.trim(&1) == ""))

        IO.iodata_to_binary([before, section, blank, tail])
    end
  end

  defp continues_block?(line), do: String.trim(line) == "" or String.match?(line, ~r/^[ \t]/)

  defp read_section(read, keys) do
    Enum.reduce(keys, read, fn
      key, %{} = map -> Map.get(map, key)
      _key, _other -> nil
    end)
  end

  defp insert_entry(text, [], entry, depth), do: {:ok, indent(entry, depth) <> text}

  defp insert_entry(text, [key | keys], entry, depth) do
    case split_header(text, key, depth) do
      {:ok, before, line, rest} ->
        {block, tail} = split_block(rest, depth)

        with {:ok, block} <- insert_entry(block, keys, entry, depth + 1),
             do: {:ok, before <> line <> block <> tail}

      :none ->
        {:ok, add_section(text, [key | keys], indent(entry, depth + length(keys) + 1), depth)}

      :one_line ->
        :one_line
    end
  end

  defp insert_item(text, section, lines) do
    case split_header(text, section, 0) do
      {:ok, before, line, rest} ->
        {:ok, before <> line <> list_item(lines, item_depth(rest)) <> rest}

      :none ->
        {:ok, add_section(text, [section], list_item(lines, 1), 0)}

      :one_line ->
        :one_line
    end
  end

  defp split_header(text, key, depth) do
    pad = String.duplicate("  ", depth)
    key = Regex.escape(key)

    case Regex.split(~r/^#{pad}#{key}:[ \t]*(#.*)?\n/m, text, parts: 2, include_captures: true) do
      [before, line, rest] -> {:ok, before, line, rest}
      [_none] -> if Regex.match?(~r/^#{pad}#{key}:/m, text), do: :one_line, else: :none
    end
  end

  defp split_block(rest, depth) do
    pad = String.duplicate("  ", depth + 1)

    {block, tail} =
      rest
      |> String.split(~r/(?<=\n)/)
      |> Enum.split_while(&(String.trim(&1) == "" or String.starts_with?(&1, pad)))

    {Enum.join(block), Enum.join(tail)}
  end

  defp add_section(text, keys, entry, 0),
    do: text <> finish(text) <> "\n" <> headers(keys, 0) <> entry

  defp add_section(text, keys, entry, depth), do: headers(keys, depth) <> entry <> text

  defp headers(keys, depth) do
    keys
    |> Enum.with_index(depth)
    |> Enum.map_join(fn {key, at} -> String.duplicate("  ", at) <> key <> ":\n" end)
  end

  defp item_depth(rest) do
    case Regex.run(~r/\A(?:[ \t]*\n)*( *)- /, rest) do
      [_match, pad] -> div(String.length(pad), 2)
      nil -> 1
    end
  end

  defp list_item([first | more], depth) do
    pad = String.duplicate("  ", depth)
    Enum.map_join([pad <> "- " <> first | Enum.map(more, &(pad <> "  " <> &1))], &(&1 <> "\n"))
  end

  defp finish(text), do: if(String.ends_with?(text, "\n"), do: "", else: "\n")

  defp indent(text, depth \\ 1) do
    pad = String.duplicate("  ", depth)

    text
    |> String.split("\n")
    |> Enum.map_join("\n", fn
      "" -> ""
      line -> pad <> line
    end)
  end

  defp config(dirs, name) do
    {:ok, safe} = Path.safe_relative(name)
    Dirs.config(dirs, safe)
  end
end
