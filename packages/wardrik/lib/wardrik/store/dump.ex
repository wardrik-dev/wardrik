defmodule Wardrik.Store.Dump do
  @moduledoc """
  Copies everything a store holds to lines of text, and back into an empty store. Use it to back up
  a store, or to move from one adapter to another.

  `Wardrik.Store` holds everything that Wardrik keeps, and [Storage](storage.md) introduces its
  adapters.

      lines = Wardrik.Store.Dump.read(store)
      lines |> Stream.into(File.stream!("wardrik.dump")) |> Stream.run()

      {:ok, count} = Wardrik.Store.Dump.write(other, File.stream!("wardrik.dump"))

  Both functions take a store that runs, and ignore its scope.

  ## While the store is written to

  A dump is the store as it was at one moment, even if the store is written to as you read it. No
  adapter needs to lock anything. `read/2` reads every key, then lists the keys' versions again. It
  reads what changed since, and repeats until nothing did. Each repeat reads less, so it takes less
  time. If the store never holds still for that long, the dump ends with an error.

  ## Format

  Each line is JSON, in ASCII:

    * The first line is `{"wardrik_dump": 1}`, with the fields given as `:about`.
    * `{"key": ..., "value": ...}` is a key and its value in the store's JSON text. A later line for
      a key replaces an earlier one.
    * `{"key": ..., "deleted": true}` is a key deleted during the dump.
    * The last line is `{"end": true}`, or `{"error": ...}` if the dump failed. A file with no
      `end` line isn't whole, and `write/2` refuses it before it writes anything.

  A dump holds what the store holds. Secrets in it are still sealed with the vault's key, which the
  store doesn't hold, so keep that key too.
  """

  @version 1
  @batch 100
  @settle_ms 30_000

  @typedoc "What the first line of a dump says."
  @type about() :: %{String.t() => term()}

  @doc """
  Returns a stream of the dump's lines, each ending in a newline.

  ## Options

    * `:about` - more fields for the first line, in a map with string keys.
    * `:settle` - how many milliseconds to go on reading changes for, after every key was read
      once. #{@settle_ms} unless set.
  """
  @spec read(Wardrik.Store.t(), about: about(), settle: pos_integer()) :: Enumerable.t()
  def read(%Wardrik.Store{} = store, opts \\ []) do
    settle = Keyword.get(opts, :settle, @settle_ms)

    header =
      opts
      |> Keyword.get(:about, %{})
      |> Map.put("wardrik_dump", @version)

    first = Stream.map([header], &encode/1)
    rest = Stream.resource(fn -> start(settle) end, &read_next(store, &1), fn _state -> :ok end)
    Stream.concat(first, rest)
  end

  defp start(settle),
    do: %{read: %{}, batches: [], settle: settle, deadline: :none, whole?: false}

  defp read_next(_store, :done), do: {:halt, :done}

  defp read_next(store, %{batches: [paths | rest]} = state) do
    found = Wardrik.Store.lookup_paths(store, paths)
    lines = for {path, text, _vsn} <- found, do: encode(%{"key" => path, "value" => text})
    read = for {path, _text, vsn} <- found, into: state.read, do: {path, vsn}
    {lines, %{state | batches: rest, read: read}}
  end

  defp read_next(store, %{batches: []} = state) do
    listed = Wardrik.Store.list_paths(store)
    current = Map.new(listed)
    changed = for {path, vsn} <- listed, state.read[path] != vsn, do: path
    gone = for {path, _vsn} <- state.read, not is_map_key(current, path), do: path
    read_changes(state, Enum.sort(changed), Enum.sort(gone))
  end

  defp read_changes(%{whole?: true}, [], []), do: {[encode(%{"end" => true})], :done}

  defp read_changes(%{whole?: false} = state, changed, []),
    do: {[], %{state | batches: Enum.chunk_every(changed, @batch), whole?: true}}

  defp read_changes(state, changed, gone) do
    now = System.monotonic_time(:millisecond)
    deadline = if state.deadline == :none, do: now + state.settle, else: state.deadline

    if now > deadline do
      {[encode(%{"error" => "the store kept changing while it was read"})], :done}
    else
      lines = for path <- gone, do: encode(%{"key" => path, "deleted" => true})
      batches = Enum.chunk_every(changed, @batch)
      read = Map.drop(state.read, gone)
      {lines, %{state | batches: batches, read: read, deadline: deadline}}
    end
  end

  @doc """
  Writes the dump in `lines` to `store`. Returns how many keys the store then holds.

  It reads `lines` twice, first to check that the dump is whole, so give a stream that can be read
  again, such as `File.stream!/1`. It refuses a store that holds anything, so a dump never mixes
  with other data.
  """
  @spec write(Wardrik.Store.t(), Enumerable.t()) ::
          {:ok, non_neg_integer()} | {:error, String.t()}
  def write(%Wardrik.Store{} = store, lines) do
    with {:ok, _about} <- check(lines),
         :ok <- check_empty(store) do
      write_lines(store, lines)
    end
  end

  @doc "Checks that `lines` are a whole dump that this release reads. Returns its first line."
  @spec check(Enumerable.t()) :: {:ok, about()} | {:error, String.t()}
  def check(lines) do
    decoded = Stream.map(lines, &JSON.decode/1)

    case Enum.reduce_while(decoded, :start, &check_line/2) do
      {:ended, about} -> {:ok, about}
      {:error, why} -> {:error, why}
      _unended -> {:error, "The dump isn't whole: its last line is missing. Take it again."}
    end
  end

  defp check_line({:ok, %{"wardrik_dump" => @version} = about}, :start),
    do: {:cont, {:open, about}}

  defp check_line({:ok, %{"wardrik_dump" => version}}, :start),
    do: {:halt, {:error, "The dump is in format #{version}, which only a later release reads."}}

  defp check_line({:ok, %{"key" => _key}}, {:open, about}), do: {:cont, {:open, about}}
  defp check_line({:ok, %{"end" => true}}, {:open, about}), do: {:cont, {:ended, about}}

  defp check_line({:ok, %{"error" => why}}, {:open, _about}),
    do: {:halt, {:error, "The dump failed: #{why}. Take it again."}}

  defp check_line(_other, _state), do: {:halt, {:error, "This isn't a dump, or it's damaged."}}

  defp check_empty(store) do
    case Wardrik.Store.list_paths(store) do
      [] -> :ok
      _held -> {:error, "The store already holds data. Restore into an empty one."}
    end
  end

  defp write_lines(store, lines) do
    result =
      Enum.reduce_while(lines, :ok, fn line, :ok ->
        entry = JSON.decode!(line)
        write_entry(store, entry)
      end)

    with :ok <- result, do: {:ok, length(Wardrik.Store.list_paths(store))}
  end

  defp write_entry(store, %{"key" => path, "value" => text}) do
    case store.adapter.put(store.config, path, text, []) do
      {:ok, _vsn} -> {:cont, :ok}
      {:error, reason} -> {:halt, {:error, "Writing #{path} failed: #{inspect(reason)}"}}
    end
  end

  defp write_entry(store, %{"key" => path, "deleted" => true}) do
    case store.adapter.delete(store.config, path, []) do
      :ok -> {:cont, :ok}
      {:error, reason} -> {:halt, {:error, "Deleting #{path} failed: #{inspect(reason)}"}}
    end
  end

  defp write_entry(_store, _first_or_last), do: {:cont, :ok}

  defp encode(line), do: JSON.encode!(line, &encode_ascii/2) <> "\n"

  defp encode_ascii(text, _encoder) when is_binary(text), do: :json.encode_binary_escape_all(text)
  defp encode_ascii(value, encoder), do: JSON.protocol_encode(value, encoder)
end
