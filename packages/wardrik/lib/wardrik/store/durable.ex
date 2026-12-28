if Code.ensure_loaded?(DurableServer.StorageBackend) do
  defmodule Wardrik.Store.Durable do
    @moduledoc """
    A `DurableServer` backend that keeps WardrikCore's agents in a store.

        {WardrikCore, backend: {Wardrik.Store.Durable, store: store}}

    Agents are kept as JSON under the store's `durable` scope. DurableServer's own data about
    each, such as which node runs it, is kept beside it in DurableServer's form. Another
    DurableServer kept here returns JSON from its `dump_state/1`.

    A saved state this release can't read is never replaced or skipped quietly:

      * It's noted with why, once for each state, with a warning. See `fetch_unreadable_reason/2`.
      * Discovery passes it over, and starting it again is refused with
        `{:unreadable, reason}`. Only `discard/2` removes it.

    A saved state can hold long lists, such as an agent's conversation. The backend keeps each
    list longer than 16 items in pages of up to 16 items, in the `pages` scope beside the
    state. Each page is named by a hash of its items. A save writes only the pages that the
    previous save didn't have, and removes the pages that the new state no longer uses. Saving
    an agent after each step of a long conversation therefore writes only the last page or two,
    not the whole conversation again.

    A save writes each new page only where the page isn't there yet, and then writes the state.
    A page's key therefore never names other items, and every page is in the store before a
    state that uses it. Where the store keeps a copy on each node, a node can read a state
    before its own copy of the state's pages arrives. The read then asks the store's nodes for
    the missing pages, with `Wardrik.Store.lookup_consistent/2`, before it decides that a page is
    gone. A read that DurableServer asks to be consistent reads the state that way too.

    A save that the store fails, for example when every connection to it stays busy, is tried
    again up to three times, after waits that double from about a second up to four seconds.
    DurableServer stops the agent only if the last try fails too, since a save it can't make is a
    lost change. The agent waits meanwhile, so a busy store slows agents down instead of stopping
    them. A save that conflicts with another write isn't tried again. A page that a failed save
    wrote, or that the store failed to remove, stays in the store until the agent is discarded.

    Listings name each saved state and its version, without the state itself. DurableServer's
    discovery then reads only the states it might start, and doesn't read sleeping agents again
    until they change.

    ## Options

      * `:store` - required. The `Wardrik.Store` to keep agents in.
      * `:heartbeat_interval_ms` - `10_000` unless set.
      * `:discovery_interval_ms` - `30_000` unless set.
    """

    @behaviour DurableServer.StorageBackend

    alias DurableServer.StoredState

    require Logger

    @max_retries 5
    @retries [attempts: 3, max_wait: 4_000]
    @page_size 16
    @pages "$pages"

    @impl DurableServer.StorageBackend
    def init_backend(opts) when is_map(opts) do
      opts
      |> Map.to_list()
      |> init_backend()
    end

    def init_backend(opts) do
      heartbeat = Keyword.get(opts, :heartbeat_interval_ms, 10_000)
      store = Keyword.fetch!(opts, :store)

      {:ok,
       %{
         state: durable(store),
         defaults: %{
           heartbeat_tracking_mode: :poll,
           discovery_interval_ms: Keyword.get(opts, :discovery_interval_ms, 30_000),
           heartbeat_interval_ms: heartbeat,
           heartbeat_reconcile_interval_ms: heartbeat
         },
         features: %{list_includes_body?: false, conditional_delete?: true}
       }}
    end

    @impl DurableServer.StorageBackend
    def ensure_ready(_store), do: :ok

    @impl DurableServer.StorageBackend
    def get_object(store, key, opts) do
      store
      |> lookup_state(key, Keyword.get(opts, :consistent, false))
      |> read_state(store, key)
    end

    defp lookup_state(store, key, true), do: Wardrik.Store.lookup_consistent(store, key)
    defp lookup_state(store, key, false), do: {:ok, Wardrik.Store.lookup(store, key)}

    defp read_state({:ok, {value, vsn}}, store, key), do: read(store, key, value, vsn)
    defp read_state({:ok, nil}, _store, _key), do: {:error, :not_found}
    defp read_state({:error, reason}, _store, _key), do: {:error, reason}

    defp read(store, key, value, vsn) do
      hashes = unique_hashes(value)

      with {:ok, pages} <- read_pages(store, key, hashes) do
        hashes
        |> join_pages(value, pages)
        |> decode(store, key, value, vsn)
      end
    end

    # DurableServer takes a state it can't load as never written; try_claim/3 then refuses it.
    defp decode(joined, store, key, value, vsn) do
      with {:ok, joined} <- joined,
           {:ok, body} <- body(joined) do
        {:ok, %{body: body, etag: etag(vsn)}}
      else
        {:error, reason} ->
          note(store, key, reason, value)
          {:error, :not_found}
      end
    end

    @impl DurableServer.StorageBackend
    def list_all_objects_stream(store, prefix, _opts),
      do:
        for({key, vsn} <- Wardrik.Store.versions(store, prefix), do: %{key: key, etag: etag(vsn)})

    @impl DurableServer.StorageBackend
    def put_object(store, key, data, opts) do
      with {:ok, put_opts} <- condition(opts),
           {:ok, vsn} <- save_retrying(store, key, data, put_opts) do
        {:ok, %{body: data, etag: etag(vsn)}}
      end
    end

    @impl DurableServer.StorageBackend
    def delete_object(store, key), do: delete_object(store, key, [])

    @impl DurableServer.StorageBackend
    def delete_object(store, key, opts) do
      with {_value, current} <- Wardrik.Store.lookup(store, key),
           {:ok, vsn} <- expect(opts, current) do
        store
        |> Wardrik.Store.delete(key, if_vsn: vsn)
        |> delete(store, key)
      else
        nil -> {:error, :not_found}
        {:error, reason} -> {:error, reason}
      end
    end

    @impl DurableServer.StorageBackend
    def try_claim(store, key, body) do
      case save(store, key, body, if_vsn: nil) do
        {:ok, vsn} -> {:ok, {:claimed, etag(vsn)}}
        {:error, :conflict} -> hold(store, key)
        {:error, reason} -> {:error, reason}
      end
    end

    @impl DurableServer.StorageBackend
    def update_object(store, key, update, opts),
      do: update(store, key, update, Keyword.get(opts, :max_retries, @max_retries))

    @impl DurableServer.StorageBackend
    def encode(_store, data), do: {:ok, store(data)}

    @impl DurableServer.StorageBackend
    def decode(_store, data), do: body(data)

    defp save_retrying(store, key, data, put_opts) do
      @retries
      |> WardrikCore.Retry.run(fn -> save(store, key, data, put_opts) end,
        transient: &transient/1,
        announce: &announce(key, &1)
      )
      |> take_answer()
    end

    defp transient({:error, :conflict}), do: nil
    defp transient({:error, reason}), do: reason
    defp transient({:ok, _vsn}), do: nil

    defp announce(key, retry) do
      Logger.warning(
        "Retrying the save of #{key} in #{retry.wait_ms} ms, try #{retry.attempt} of #{retry.attempts}: #{inspect(retry.reason)}"
      )
    end

    defp take_answer({:ok, answer}), do: answer
    defp take_answer({:spent, answer, _tries}), do: answer

    defp save(store, key, data, put_opts) do
      {value, pages} =
        data
        |> store()
        |> split_pages(%{})

      kept = read_hashes(store, key)
      unused = kept -- Map.keys(pages)

      with :ok <- write_pages(store, key, Map.drop(pages, kept)),
           {:ok, vsn} <- Wardrik.Store.put(store, key, value, put_opts) do
        _dropped = drop_unused(store, key, unused)
        {:ok, vsn}
      end
    end

    defp read_hashes(store, key) do
      case Wardrik.Store.lookup(store, key) do
        {value, _vsn} -> unique_hashes(value)
        nil -> []
      end
    end

    defp write_pages(store, key, pages) do
      paged = pages(store)

      Enum.reduce_while(pages, :ok, fn {hash, items}, :ok ->
        case Wardrik.Store.put(paged, page_key(key, hash), items, if_vsn: nil) do
          {:ok, _vsn} -> {:cont, :ok}
          {:error, :conflict} -> {:cont, :ok}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)
    end

    defp drop_unused(store, key, hashes) do
      paged = pages(store)

      Enum.reduce_while(hashes, :ok, fn hash, :ok ->
        case Wardrik.Store.delete(paged, page_key(key, hash)) do
          :ok -> {:cont, :ok}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)
    end

    defp drop_all_pages(store, key) do
      paged = pages(store)
      prefix = key <> "/"

      for page <- Wardrik.Store.keys(paged, prefix),
          page_of?(page, prefix),
          do: :ok = Wardrik.Store.delete(paged, page)

      :ok
    end

    defp page_of?(page, prefix) do
      hash = String.replace_prefix(page, prefix, "")
      byte_size(hash) == 64 and not String.contains?(hash, "/")
    end

    defp join_pages(hashes, value, pages) do
      if Enum.all?(hashes, &Map.has_key?(pages, &1)),
        do: {:ok, join(value, pages)},
        else: {:error, "some of the pages it was saved in are missing"}
    end

    defp read_pages(_store, _key, []), do: {:ok, %{}}

    defp read_pages(store, key, hashes) do
      paged = pages(store)
      keys = Enum.map(hashes, &page_key(key, &1))
      found = Wardrik.Store.lookup_many(paged, keys)

      kept =
        for hash <- hashes,
            {items, _vsn} <- [Map.get(found, page_key(key, hash))],
            into: %{},
            do: {hash, items}

      hashes
      |> Enum.reject(&Map.has_key?(kept, &1))
      |> read_lagging_pages(paged, key, kept)
    end

    defp read_lagging_pages(hashes, paged, key, kept) do
      Enum.reduce_while(hashes, {:ok, kept}, fn hash, {:ok, pages} ->
        case Wardrik.Store.lookup_consistent(paged, page_key(key, hash)) do
          {:ok, {items, _vsn}} -> {:cont, {:ok, Map.put(pages, hash, items)}}
          {:ok, nil} -> {:cont, {:ok, pages}}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)
    end

    defp split_pages(value, pages) when is_list(value) and length(value) > @page_size do
      hashed =
        value
        |> Enum.chunk_every(@page_size)
        |> Enum.map(&{hash_page(&1), &1})

      {%{@pages => Enum.map(hashed, &elem(&1, 0))}, Enum.into(hashed, pages)}
    end

    defp split_pages(%{} = value, pages) when not is_struct(value) do
      {entries, pages} =
        Enum.map_reduce(value, pages, fn {name, inner}, acc ->
          {split, acc} = split_pages(inner, acc)
          {{name, split}, acc}
        end)

      {Map.new(entries), pages}
    end

    defp split_pages(value, pages), do: {value, pages}

    defp join(%{@pages => hashes} = value, pages) when map_size(value) == 1,
      do: Enum.flat_map(hashes, &Map.fetch!(pages, &1))

    defp join(%{} = value, pages) when not is_struct(value),
      do: Map.new(value, fn {name, inner} -> {name, join(inner, pages)} end)

    defp join(value, _pages), do: value

    defp unique_hashes(value) do
      value
      |> list_hashes()
      |> Enum.uniq()
    end

    defp list_hashes(%{@pages => hashes} = value) when map_size(value) == 1, do: hashes

    defp list_hashes(%{} = value) when not is_struct(value),
      do: Enum.flat_map(value, fn {_name, inner} -> list_hashes(inner) end)

    defp list_hashes(_value), do: []

    defp hash_page(items) do
      binary = :erlang.term_to_binary(items, [:deterministic])

      :sha256
      |> :crypto.hash(binary)
      |> Base.encode16(case: :lower)
    end

    defp page_key(key, hash), do: key <> "/" <> hash

    defp hold(store, key) do
      with {value, _vsn} <- Wardrik.Store.lookup(store, key),
           {:error, reason} <- body(value) do
        note(store, key, reason, value)
        {:error, {:unreadable, reason}}
      else
        _held -> {:error, :already_claimed}
      end
    end

    @doc """
    Returns why the saved state `key` can't be read, if a read found it so and it hasn't been
    written since. `store` is the one given as `:store`.

        Wardrik.Store.Durable.fetch_unreadable_reason(store, "wardrik/agents/acme.drafts")
        #=> {:ok, "it holds a policy_ask, which none of its middleware or capabilities reads"}
    """
    @spec fetch_unreadable_reason(Wardrik.Store.t(), String.t()) :: {:ok, String.t()} | :error
    def fetch_unreadable_reason(store, key) do
      store
      |> list_unreadable_reasons([key])
      |> Map.fetch(key)
    end

    @doc """
    Returns, by key, why each of the saved states `keys` that can't be read can't be. Each reason
    is what `fetch_unreadable_reason/2` returns. The others are left out. It reads the notes of all
    the keys at once, and then only the states that have one.
    """
    @spec list_unreadable_reasons(Wardrik.Store.t(), [String.t()]) :: %{String.t() => String.t()}
    def list_unreadable_reasons(store, keys) do
      durable = durable(store)

      noted =
        durable
        |> notes()
        |> Wardrik.Store.lookup_many(keys)

      states = lookup_states(durable, Map.keys(noted))

      for {key, {%{"reason" => reason, "state" => state}, _note_vsn}} <- noted,
          {value, _vsn} <- [states[key]],
          fingerprint(value) == state,
          into: %{},
          do: {key, reason}
    end

    defp lookup_states(_durable, []), do: %{}
    defp lookup_states(durable, keys), do: Wardrik.Store.lookup_many(durable, keys)

    @doc """
    Reads the saved state `key`. Returns `:ok` if it's readable or there's none, or the
    reason that `fetch_unreadable_reason/2` returns when it can't be read.
    """
    @spec check(Wardrik.Store.t(), String.t()) :: :ok | {:error, String.t()}
    def check(store, key) do
      durable = durable(store)

      with {value, _vsn} <- Wardrik.Store.lookup(durable, key),
           {:error, reason} <- body(value) do
        note(durable, key, reason, value)
        {:error, reason}
      else
        _readable_or_none ->
          case fetch_unreadable_reason(store, key) do
            {:ok, reason} -> {:error, reason}
            :error -> :ok
          end
      end
    end

    @doc """
    Notes that the agent reading the saved state `key` found it unreadable, and why.
    `fetch_unreadable_reason/2` returns the reason until the state is written again.
    """
    @spec note(Wardrik.Store.t(), String.t(), String.t()) :: :ok
    def note(store, key, reason) do
      durable = durable(store)

      case Wardrik.Store.lookup(durable, key) do
        {value, _vsn} -> note(durable, key, reason, value)
        nil -> :ok
      end
    end

    @doc "Removes the saved state `key` and its note, for example when starting it over."
    @spec discard(Wardrik.Store.t(), String.t()) :: :ok | {:error, term()}
    def discard(store, key) do
      durable = durable(store)
      notes = notes(durable)

      with :ok <- Wardrik.Store.delete(durable, key),
           :ok <- drop_all_pages(durable, key),
           do: Wardrik.Store.delete(notes, key)
    end

    defp note(store, key, reason, value) do
      notes = notes(store)
      state = fingerprint(value)

      case Wardrik.Store.lookup(notes, key) do
        {%{"state" => ^state}, _note_vsn} -> :ok
        {_older, note_vsn} -> write_note(notes, key, reason, state, note_vsn)
        nil -> write_note(notes, key, reason, state, nil)
      end
    end

    # Each node that reads the state may find it unreadable at once; only one notes it, and says so.
    defp write_note(notes, key, reason, state, note_vsn) do
      note = %{"reason" => reason, "state" => state}

      case Wardrik.Store.put(notes, key, note, if_vsn: note_vsn) do
        {:ok, _vsn} -> Logger.warning("The saved state #{key} can't be read: #{reason}.")
        {:error, :conflict} -> :ok
      end
    end

    defp durable(store), do: Wardrik.Store.scope(store, "durable")

    defp notes(durable), do: Wardrik.Store.scope(durable, "unreadable")

    defp pages(durable), do: Wardrik.Store.scope(durable, "pages")

    # DurableServer writes its own data, such as which node runs the server, beside the state;
    # a note lasts until the state itself changes.
    defp fingerprint(value) do
      kept = Map.get(value, "state", value)

      :sha256
      |> :crypto.hash(:erlang.term_to_binary(kept, [:deterministic]))
      |> Base.encode16(case: :lower)
    end

    defp update(_store, _key, _update, retries) when retries < 0,
      do: {:error, :max_retries_exceeded}

    defp update(store, key, update, retries) do
      with {:ok, current} <- get_object(store, key, []),
           {:ok, data} <- update.(current) do
        case put_object(store, key, data, etag: current.etag) do
          {:error, :conflict} -> update(store, key, update, retries - 1)
          result -> result
        end
      end
    end

    defp condition(opts) do
      case Keyword.fetch(opts, :etag) do
        {:ok, etag} -> with {:ok, vsn} <- vsn(etag), do: {:ok, [if_vsn: vsn]}
        :error -> {:ok, []}
      end
    end

    defp expect(opts, current) do
      case Keyword.fetch(opts, :etag) do
        {:ok, etag} -> vsn(etag)
        :error -> {:ok, current}
      end
    end

    defp delete(:ok, store, key) do
      notes = notes(store)
      with :ok <- drop_all_pages(store, key), do: Wardrik.Store.delete(notes, key)
    end

    defp delete({:error, :conflict}, store, key) do
      if Wardrik.Store.lookup(store, key) == nil,
        do: {:error, :not_found},
        else: {:error, :conflict}
    end

    defp delete({:error, reason}, _store, _key), do: {:error, reason}

    defp store(%StoredState{} = stored_state),
      do: StoredState.to_object_store_term(stored_state)

    defp store(data), do: data

    defp body(value) do
      case StoredState.from_object_store_term(value) do
        {:ok, stored_state} -> {:ok, stored_state}
        {:error, _reason} -> {:error, "it isn't in a form this release can read"}
        :not_stored_state -> {:ok, value}
      end
    end

    defp etag(vsn) do
      vsn
      |> :erlang.term_to_binary()
      |> Base.url_encode64(padding: false)
    end

    defp vsn(etag) when is_binary(etag) do
      case Base.url_decode64(etag, padding: false) do
        {:ok, binary} -> {:ok, :erlang.binary_to_term(binary, [:safe])}
        :error -> {:error, :conflict}
      end
    rescue
      ArgumentError -> {:error, :conflict}
    end

    defp vsn(_etag), do: {:error, :conflict}
  end
end
