defmodule WardrikDaemon.CLI.Dump do
  @moduledoc false

  alias WardrikDaemon.CLI.Command
  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.CLI.Occupant
  alias WardrikDaemon.CLI.Terminal
  alias WardrikDaemon.Client
  alias WardrikDaemon.Dump

  @doc "Returns the commands that copy the store out and back in."
  @spec commands() :: [Command.t()]
  def commands do
    [
      %Command{
        name: "dump",
        group: "Daemon",
        arguments: "[FILE]",
        count: {0, :any},
        summary: "copy everything the store holds to a file, also while the daemon runs",
        details: [
          "wardrik dump wardrik.dump",
          "Without FILE, it writes to standard output, as for wardrik dump | gzip > wardrik.dump.gz.",
          "The daemon keeps working, and the dump is its store as it was at one moment. If the",
          "daemon is stopped, the command opens the store itself.",
          "Secrets stay sealed with the vault's key, which isn't in the dump. Keep it too."
        ],
        run: &dump/3
      },
      %Command{
        name: "restore",
        group: "Daemon",
        arguments: "FILE",
        count: 1,
        summary: "fill an empty store from a dump, while the daemon is stopped",
        details: [
          "wardrik restore wardrik.dump",
          "FILE is - for standard input. The store is the one that config.yaml names now, so set",
          "storage first to move between disk, Postgres and S3."
        ],
        run: &restore/3
      }
    ]
  end

  defp dump([], _flags, cx), do: copy(cx, &IO.write/1)

  defp dump([path], _flags, cx) do
    partial = path <> ".partial"

    with {:ok, file} <- open_new(partial),
         :ok <- save(cx, file, partial),
         :ok <- File.rename(partial, path) do
      Context.report_done(cx, nil, [
        "Saved everything to #{path}. Its secrets are sealed with the vault's key, which isn't in it, so keep a copy of that key too."
      ])
    end
  end

  defp dump(_paths, _flags, cx), do: {:error, "Usage: #{cx.program} dump [FILE]"}

  defp open_new(path) do
    with {:ok, file} <- File.open(path, [:write, :delayed_write]),
         :ok <- File.chmod(path, 0o600) do
      {:ok, file}
    else
      {:error, reason} -> {:error, "#{path} can't be written: #{:file.format_error(reason)}."}
    end
  end

  defp save(cx, file, partial) do
    copied =
      Terminal.spinning(cx.terminal, "Copying the store", fn ->
        copy(cx, &(:ok = IO.binwrite(file, &1)))
      end)

    closed = File.close(file)
    lines = File.stream!(partial)

    with :ok <- finish(closed, copied),
         {:ok, _about} <- Wardrik.Store.Dump.check(lines) do
      :ok
    else
      {:error, why} ->
        _removed = File.rm(partial)
        {:error, why}
    end
  end

  defp finish(:ok, copied), do: copied

  defp finish({:error, reason}, _copied),
    do: {:error, "Writing failed: #{:file.format_error(reason)}."}

  defp copy(cx, write) do
    case read_from_daemon(cx, write) do
      {:stopped, _why} -> Dump.with_store(cx.env, &write_all(&1, write))
      copied -> copied
    end
  end

  defp read_from_daemon(cx, write) do
    with {:ok, client} <- Context.client(cx),
         :ok <- Client.dump(client, write) do
      :ok
    else
      {:error, "unavailable", why} -> explain_stop(cx, why)
      {:error, _type, why} -> {:error, why}
      {:error, why} -> explain_stop(cx, why)
    end
  end

  defp explain_stop(%{env: %{"WARDRIK_URL" => _url}}, why), do: {:error, why}

  defp explain_stop(cx, why),
    do: if(running?(cx), do: {:error, why}, else: {:stopped, why})

  defp write_all(store, write) do
    store
    |> Dump.read()
    |> Enum.each(write)
  end

  defp restore([path], _flags, cx) do
    if running?(cx),
      do: {:error, "The daemon is running. Stop it first with #{cx.program} stop."},
      else: fill(cx, path)
  end

  defp fill(cx, "-") do
    path = Path.join(System.tmp_dir!(), "wardrik-#{System.pid()}.dump")
    {:ok, file} = open_new(path)

    :stdio
    |> IO.stream(:line)
    |> Enum.each(&(:ok = IO.binwrite(file, &1)))

    :ok = File.close(file)
    filled = fill(cx, path)
    _removed = File.rm(path)
    filled
  end

  defp fill(cx, path) do
    if File.regular?(path),
      do: write_store(cx, File.stream!(path)),
      else: {:error, "There's no file #{path}."}
  end

  defp write_store(cx, lines) do
    filled =
      Terminal.spinning(cx.terminal, "Filling the store", fn ->
        Dump.with_store(cx.env, &Dump.write(&1, lines))
      end)

    with {:ok, count} <- filled do
      said =
        "Restored #{count} keys. To read their secrets, the daemon needs the vault's key they were sealed with."

      Context.report_done(cx, %{"keys" => count}, said)
    end
  end

  defp running?(cx) do
    occupant = Occupant.find(cx.env)
    occupant != nil and Occupant.serves?(occupant, cx.env)
  end
end
