defmodule WardrikDaemon.Rest do
  @moduledoc """
  Gives agents the HTTP APIs `config.yaml`'s `rest` names, each as a tool group of the same name.

      tools: [ga4]

    * Each API's description is read as the daemon starts. One that doesn't read is logged, and
      read again each minute. Until it reads, it offers no tools.
    * An agent waits for the first read of its API, and never for a later one.
    * An API is kept in `Wardrik.ToolCache`. Its description can be many megabytes, and every process
      that uses its tools then shares one copy.
    * A description's URL is checked as any URL the daemon reaches is. See `WardrikDaemon.Egress`.
    * The agent's org must use the API. See `WardrikDaemon.Config.Orgs`.

  It also reads the APIs that people save, for `WardrikDaemon.OwnedAPIs`:

    * A saved API's description is read when it's saved, and on each node the first time an agent
      uses it after the node starts. It's never read again on a timer.
    * One copy is kept for each name, description and options, however many owners save it.
    * A saved API's description is only ever read from a URL.
    * A loaded API larger than 20 MB is refused.
    * When a description doesn't read, agents get none of its tools, and it's read again when an
      agent uses it a minute or more later.

  See `WardrikDaemon.Config.Rest` and `WardrikRest`.
  """

  @behaviour Wardrik.Capability

  use GenServer

  alias Wardrik.Reason
  alias Wardrik.ToolCache
  alias WardrikDaemon.Config
  alias WardrikDaemon.Config.Orgs
  alias WardrikDaemon.Config.Rest, as: Entry
  alias WardrikDaemon.Owners

  require Logger

  @readers %{discovery: WardrikRest.Discovery, openapi: WardrikRest.OpenAPI}

  @retry :timer.minutes(1)

  @doc "Returns the name the APIs are held under for `wardrik`, such as `MyWardrik.Rest`."
  @spec name(atom()) :: atom()
  def name(wardrik), do: Module.concat(wardrik, Rest)

  @doc "Returns each API by name, in the shape that Wardrik's `:capabilities` option takes."
  @spec capabilities(atom(), Wardrik.Store.t(), Config.t()) :: [{String.t(), {module(), map()}}]
  def capabilities(wardrik, store, config) do
    for {name, _entry} <- config.rest,
        do: {name, {__MODULE__, %{rest: name(wardrik), store: store, config: config, name: name}}}
  end

  @impl Wardrik.Capability
  def tools(context, %{rest: rest, store: store, config: config, name: name}) do
    org = Owners.org_of(store, {:agent, context.agent_id})

    with true <- Orgs.serves?(config, kind: :rest, name: name, org: org),
         %WardrikRest.API{} = api <- fetch_api(rest, name) do
      WardrikRest.tools(context, apis: [api])
    else
      _none -> []
    end
  end

  defp fetch_api(rest, name) do
    key = {rest, name}

    with :reading <- ToolCache.get(key, :reading) do
      :ok = GenServer.call(rest, :await_read, :infinity)
      ToolCache.get(key, :unread)
    end
  end

  @doc """
  Returns the saved API `saved`, `{name, entry}`, and reads its description if this node hasn't yet.
  Returns why it can't be read.
  """
  @spec fetch_saved(atom(), {String.t(), Entry.t()}) ::
          {:ok, WardrikRest.API.t()} | {:error, String.t()}
  def fetch_saved(rest, saved) do
    case ToolCache.get({rest, saved}) do
      %WardrikRest.API{} = api -> {:ok, api}
      nil -> GenServer.call(rest, {:fetch_saved, saved}, :infinity)
    end
  end

  @doc "Reads the description of the saved API `saved` now, from what was saved. Returns why it can't."
  @spec read_saved(atom(), {String.t(), Entry.t()}) :: :ok | {:error, String.t()}
  def read_saved(rest, saved), do: GenServer.call(rest, {:read_saved, saved}, :infinity)

  @doc "Forgets the saved API `saved` on this node, once no owner saves it."
  @spec forget_saved(atom(), {String.t(), Entry.t()}) :: :ok
  def forget_saved(rest, saved), do: GenServer.call(rest, {:forget_saved, saved})

  @doc """
  Starts the process that reads the APIs.

    * `:name` - what it's started under. See `name/1`.
    * `:apis` - `config.yaml`'s `rest`, read by `WardrikDaemon.Config.Rest`.
    * `:dir` - where a description's path is from.
    * `:egress` - checks each URL. See `WardrikDaemon.Egress`.
    * `:req_options` - merged into every request. `[]` unless set.
    * `:largest` - the most bytes that a saved API may take once read. 20 MB unless set.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    opts =
      Keyword.validate!(opts, [
        :name,
        :apis,
        :dir,
        :egress,
        req_options: [],
        largest: 20 * 1024 * 1024
      ])

    GenServer.start_link(__MODULE__, Map.new(opts), name: opts[:name])
  end

  @impl GenServer
  def init(settings) do
    state = Map.put(settings, :failed, %{})
    {:ok, state, {:continue, {:read, settings.apis}}}
  end

  @impl GenServer
  def handle_continue({:read, apis}, settings), do: read(apis, settings)

  @impl GenServer
  def handle_info({:read, apis}, settings), do: read(apis, settings)

  @impl GenServer
  def handle_call(:await_read, _from, settings), do: {:reply, :ok, settings}

  def handle_call({:fetch_saved, saved}, _from, state) do
    {reply, state} = fetch_once(saved, state)
    {:reply, reply, state, :hibernate}
  end

  def handle_call({:read_saved, saved}, _from, state) do
    {reply, state} = share_saved(saved, state)

    case reply do
      {:ok, _api} -> {:reply, :ok, state, :hibernate}
      {:error, reason} -> {:reply, {:error, reason}, state, :hibernate}
    end
  end

  def handle_call({:forget_saved, saved}, _from, state) do
    :ok = ToolCache.delete({state.name, saved})
    {:reply, :ok, %{state | failed: Map.delete(state.failed, saved)}}
  end

  defp fetch_once(saved, state) do
    now = System.monotonic_time(:millisecond)

    case {ToolCache.get({state.name, saved}), state.failed[saved]} do
      {%WardrikRest.API{} = api, _failed} -> {{:ok, api}, state}
      {nil, {at, reason}} when now - at < @retry -> {{:error, reason}, state}
      {nil, _failed} -> share_saved(saved, state)
    end
  end

  defp share_saved({name, _entry} = saved, state) do
    case load_saved(saved, state) do
      {:ok, api} ->
        :ok = ToolCache.put({state.name, saved}, api)
        {{:ok, api}, %{state | failed: Map.delete(state.failed, saved)}}

      {:error, reason} ->
        Logger.warning("The saved API #{name} isn't read: #{reason}")
        failure = {System.monotonic_time(:millisecond), reason}
        {{:error, reason}, %{state | failed: Map.put(state.failed, saved, failure)}}
    end
  end

  defp load_saved({name, %Entry{reader: reader, location: url} = entry}, settings) do
    module = Map.fetch!(@readers, reader)
    opts = build_options(settings, name, entry)

    with {:ok, source} <- fetch(settings, module, url),
         {:ok, api} <- WardrikRest.API.load(source, opts),
         :ok <- check_size(settings, name, api),
         do: {:ok, api}
  end

  defp check_size(%{largest: largest}, name, api) do
    bytes = :erlang.external_size(api)

    if bytes > largest,
      do:
        {:error,
         "#{name} takes #{format_size(bytes)}, more than the #{format_size(largest)} allowed. Offer fewer of its operations with only, or use a smaller description."},
      else: :ok
  end

  defp read(apis, settings) do
    case Enum.reject(apis, &read?(&1, settings)) do
      [] -> :ok
      unread -> Process.send_after(self(), {:read, unread}, @retry)
    end

    {:noreply, settings, :hibernate}
  end

  defp read?({name, entry}, settings) do
    key = {settings.name, name}

    case load(settings, name, entry) do
      {:ok, api} ->
        :ok = ToolCache.put(key, api)
        true

      {:error, reason} ->
        Logger.warning("rest.#{name} isn't read: #{reason} It's read again in a minute.")
        mark_unread(key)
        false
    end
  end

  defp mark_unread(key) do
    if ToolCache.get(key, :reading) == :reading,
      do: ToolCache.put(key, :unread)
  end

  defp load(settings, name, %Entry{} = entry) do
    opts = build_options(settings, name, entry)
    with {:ok, source} <- describe(settings, entry), do: WardrikRest.API.load(source, opts)
  end

  defp format_size(bytes) when bytes >= 1024 * 1024,
    do: "#{Float.round(bytes / (1024 * 1024), 1)} MB"

  defp format_size(bytes), do: "#{Float.round(bytes / 1024, 1)} KB"

  defp build_options(settings, name, %Entry{options: options}),
    do: [name: name, egress: settings.egress, req_options: settings.req_options] ++ options

  defp describe(settings, %Entry{reader: reader, location: location}) do
    module = Map.fetch!(@readers, reader)

    if URI.parse(location).scheme in ["http", "https"],
      do: fetch(settings, module, location),
      else: file(settings, module, location)
  end

  defp fetch(settings, module, url) do
    with :ok <- settings.egress.(url),
         do: {:ok, {module, url: url, req_options: settings.req_options}}
  end

  # OpenAPI reads its own files, in JSON or YAML; a Discovery document is JSON.
  defp file(settings, WardrikRest.OpenAPI, path),
    do: {:ok, {WardrikRest.OpenAPI, path: Path.expand(path, settings.dir)}}

  defp file(settings, module, path) do
    full = Path.expand(path, settings.dir)

    with {:ok, text} <- File.read(full),
         {:ok, document} <- JSON.decode(text) do
      {:ok, {module, document: document}}
    else
      {:error, reason} -> {:error, "#{full} doesn't read: #{Reason.message(reason)}."}
    end
  end
end
