defmodule WardrikDaemon.AgentRecords do
  @moduledoc """
  Keeps a record of each agent the daemon made.

      %{id: "agt_01JF8X5RQ2M3V9ZK0B7Y4T6WHN", org: "acme", owner: "acme/@jon", name: "notes", source: :file, from: nil, held_until: ~U[1970-01-01 00:00:00Z]}

    * IDs are `agt_` and a `WardrikDaemon.ULID`. Nothing is read from them.
    * `source` is `:file` for an agent an agent file declares, `:api` for one made through the API.
    * `from` is the ID of the agent that this agent is defined from, or `nil`. A member's own
      agent has a `from`.
    * A name is unique in its org. Once an agent is gone, its name is free and a new agent of
      that name gets a new ID.
    * `held_until` holds the name for the request that makes the agent, for a minute, while the
      agent isn't defined yet. A request that makes an agent of the same name meanwhile finds the
      name taken. The request releases the name with `release/2` once its agent is defined. A record
      left by a request that stopped before then frees the name when the minute ends.
  """

  @behaviour Wardrik.Format

  alias WardrikDaemon.Owners
  alias WardrikDaemon.ULID

  @name ~r/\A[A-Za-z0-9][A-Za-z0-9_.-]{0,63}\z/
  @held_for 60
  @long_ago ~U[1970-01-01 00:00:00Z]

  @type t() :: %{
          id: String.t(),
          org: String.t(),
          owner: String.t(),
          name: String.t(),
          source: :file | :api,
          from: String.t() | nil,
          held_until: DateTime.t()
        }

  @doc "Returns whether `name` is an agent's name: letters, digits, `_`, `.` and `-`, at most 64."
  @spec name?(term()) :: boolean()
  def name?(name), do: is_binary(name) and Regex.match?(@name, name)

  @doc """
  Returns NAME from `agent:NAME`. People refer to an agent as `agent:NAME`.

      WardrikDaemon.AgentRecords.subject("agent:triage")
      #=> {:ok, "triage"}
  """
  @spec subject(term()) :: {:ok, String.t()} | :error
  def subject("agent:" <> name), do: if(name?(name), do: {:ok, name}, else: :error)
  def subject(_other), do: :error

  @doc "Returns whether `record` is of an agent an agent file declares."
  @spec file?(t()) :: boolean()
  def file?(%{source: :file}), do: true
  def file?(_record), do: false

  @doc "Returns the record of the agent `id`, or `:error` if the daemon made none."
  @spec fetch(Wardrik.Store.t(), String.t()) :: {:ok, t()} | :error
  def fetch(store, id) do
    store = records(store)

    case Wardrik.Store.get(store, record_key(id)) do
      %{id: ^id} = record -> {:ok, record}
      nil -> :error
    end
  end

  @doc "Returns the records of the agents `ids`, by ID, in one read. An agent without one is left out."
  @spec fetch_many(Wardrik.Store.t(), [String.t()]) :: %{String.t() => t()}
  def fetch_many(_store, []), do: %{}

  def fetch_many(store, ids) do
    keys = Enum.map(ids, &record_key/1)

    store
    |> records()
    |> Wardrik.Store.lookup_many(keys)
    |> Map.new(fn {_key, {record, _vsn}} -> {record.id, record} end)
  end

  @doc "Returns the record of the agent called `name` in `org`, or `:error` if there's none."
  @spec fetch_by_name(Wardrik.Store.t(), String.t(), String.t()) :: {:ok, t()} | :error
  def fetch_by_name(store, org, name) do
    store = records(store)

    case Wardrik.Store.get(store, name_key(org, name)) do
      %{} = record -> {:ok, record}
      nil -> :error
    end
  end

  @doc "Returns the records of `org`'s agents, by name."
  @spec in_org(Wardrik.Store.t(), String.t()) :: [t()]
  def in_org(store, org) do
    store = records(store)
    for {_key, record, _vsn} <- Wardrik.Store.entries(store, name_key(org, "")), do: record
  end

  @doc "Returns the records of the agents defined from the agent `id`."
  @spec list_made_from(Wardrik.Store.t(), String.t()) :: [t()]
  def list_made_from(store, id) do
    store = records(store)
    for {_key, %{from: ^id} = record, _vsn} <- Wardrik.Store.entries(store, "agents/"), do: record
  end

  @doc """
  Mints an ID for agent `:name`, owned by `:owner`, from `:source`, and records it. `:from` is the
  agent it's defined from, if any.

  The record holds its name for a minute, until `release/2`. Returns `{:error, {:taken, record}}`
  if the name is taken in the org, unless the record that holds it isn't held any more and
  `:replaces` returns `true` for it.
  """
  @spec create(Wardrik.Store.t(),
          owner: String.t(),
          name: String.t(),
          source: :file | :api,
          from: String.t() | nil,
          replaces: (t() -> boolean())
        ) :: {:ok, t()} | {:error, {:taken, t()}}
  def create(store, args) do
    store = records(store)
    owner = Keyword.fetch!(args, :owner)
    name = Keyword.fetch!(args, :name)
    replaces = Keyword.get(args, :replaces, fn _record -> false end)

    record = %{
      id: "agt_" <> ULID.generate(),
      org: Owners.org(owner),
      owner: owner,
      name: name,
      source: Keyword.fetch!(args, :source),
      from: Keyword.get(args, :from),
      held_until: DateTime.add(DateTime.utc_now(), @held_for, :second)
    }

    with :ok <- claim(store, name_key(record.org, name), record, replaces) do
      {:ok, _vsn} = Wardrik.Store.put(store, record_key(record.id), record)
      {:ok, record}
    end
  end

  # A name's claim holds its whole record, so whoever finds the name taken reads who holds it from
  # the claim itself, even where the record by ID hasn't reached this node yet. Taking a name over
  # writes only over the version read, so two can't both take it.
  defp claim(store, key, record, replaces) do
    case Wardrik.Store.put(store, key, record, if_vsn: nil) do
      {:ok, _vsn} -> :ok
      {:error, :conflict} -> hold(store, key, record, replaces)
    end
  end

  defp hold(store, key, record, replaces) do
    case Wardrik.Store.lookup(store, key) do
      nil -> claim(store, key, record, replaces)
      {holder, vsn} -> hold(store, {key, vsn}, record, replaces, holder)
    end
  end

  defp hold(store, {key, vsn}, record, replaces, holder) do
    if not held?(holder) and replaces.(holder) do
      case Wardrik.Store.put(store, key, record, if_vsn: vsn) do
        {:ok, _vsn} -> drop(store, holder)
        {:error, :conflict} -> claim(store, key, record, replaces)
      end
    else
      {:error, {:taken, holder}}
    end
  end

  defp drop(store, record), do: Wardrik.Store.delete(store, record_key(record.id))

  @doc """
  Returns `definition` with each agent that its `workspace.shared` names replaced by the agent's
  ID. `workspace.shared` names each agent of `org` as `agent:NAME`.

      AgentRecords.replace_shared_names(store, "acme", %{"workspace" => %{"shared" => %{"books" => "agent:runbooks"}}})
      #=> {:ok, %{"workspace" => %{"shared" => %{"books" => "agt_01JF8X5RQ2M3V9ZK0B7Y4T6WHN"}}}}
  """
  @spec replace_shared_names(Wardrik.Store.t(), String.t(), map()) ::
          {:ok, map()} | {:error, String.t()}
  def replace_shared_names(store, org, %{"workspace" => %{"shared" => %{} = shared}} = definition) do
    mounts = for {mount, agent} <- shared, do: {mount, mount(store, org, agent)}

    case Enum.find(mounts, &match?({_mount, :error}, &1)) do
      nil ->
        mounted = for {mount, {:ok, agent}} <- mounts, into: %{}, do: {mount, agent}
        {:ok, put_in(definition, ["workspace", "shared"], mounted)}

      {mount, :error} ->
        {:error,
         "workspace.shared.#{mount}: names no agent of #{org}. Name an agent of #{org} as agent:NAME, such as agent:runbooks."}
    end
  end

  def replace_shared_names(_store, _org, definition), do: {:ok, definition}

  defp mount(store, org, %{"agent" => name} = mount) do
    with {:ok, id} <- mount(store, org, name), do: {:ok, %{mount | "agent" => id}}
  end

  defp mount(store, org, written) when is_binary(written) do
    with {:ok, name} <- subject(written),
         {:ok, record} <- fetch_by_name(store, org, name),
         do: {:ok, record.id}
  end

  defp mount(_store, _org, _other), do: :error

  @doc "Removes `record`, freeing its name."
  @spec delete(Wardrik.Store.t(), t()) :: :ok
  def delete(store, %{id: id} = record) do
    store = records(store)
    key = name_key(record.org, record.name)

    case Wardrik.Store.lookup(store, key) do
      {%{id: ^id}, vsn} -> _deleted = Wardrik.Store.delete(store, key, if_vsn: vsn)
      _other -> :ok
    end

    Wardrik.Store.delete(store, record_key(id))
  end

  @doc """
  Releases the name that `record` holds, once its agent is defined. Returns the record as it's kept.
  A record whose name another request took over in the meantime is left as it is.
  """
  @spec release(Wardrik.Store.t(), t()) :: t()
  def release(store, %{id: id} = record) do
    store = records(store)
    released = %{record | held_until: @long_ago}
    key = name_key(record.org, record.name)

    with {%{id: ^id}, vsn} <- Wardrik.Store.lookup(store, key),
         {:ok, _vsn} <- Wardrik.Store.put(store, key, released, if_vsn: vsn) do
      {:ok, _vsn} = Wardrik.Store.put(store, record_key(id), released)
    end

    released
  end

  defp held?(%{held_until: held_until}) do
    now = DateTime.utc_now()
    DateTime.after?(held_until, now)
  end

  @impl Wardrik.Format
  def version, do: 2

  @impl Wardrik.Format
  def dump(record) do
    %{
      "id" => record.id,
      "org" => record.org,
      "owner" => record.owner,
      "name" => record.name,
      "source" => Atom.to_string(record.source),
      "from" => record.from,
      "held_until" => DateTime.to_iso8601(record.held_until)
    }
  end

  @impl Wardrik.Format
  def load(1, record) do
    held_until = DateTime.to_iso8601(@long_ago)
    load(2, Map.put(record, "held_until", held_until))
  end

  def load(
        2,
        %{"id" => id, "org" => org, "owner" => owner, "name" => name, "source" => source} = record
      )
      when source in ["file", "api"] do
    with {:ok, held_until, 0} <- DateTime.from_iso8601(record["held_until"]) do
      {:ok,
       %{
         id: id,
         org: org,
         owner: owner,
         name: name,
         source: String.to_existing_atom(source),
         from: record["from"],
         held_until: held_until
       }}
    end
  end

  defp records(store), do: Wardrik.Store.scope(store, "agent_records", format: __MODULE__)

  defp record_key(id), do: "agents/" <> URI.encode_www_form(id)

  defp name_key(org, name),
    do: "agent_names/" <> URI.encode_www_form(org) <> "/" <> URI.encode_www_form(name)
end
