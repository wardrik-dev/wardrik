defmodule WardrikDaemon.Rest do
  @moduledoc """
  Gives agents the HTTP APIs `config.yaml`'s `rest` names, each as a tool group of the same name.

      tools: [ga4]

    * Each API's description is read as the daemon starts. One that doesn't read is logged, and
      read again each minute. Until it reads, it offers no tools.
    * An agent waits for the first read of its API, and never for a later one.
    * An API is kept in `:persistent_term`. Its description can be many megabytes, and every process
      that uses its tools then shares one copy.
    * A description's URL is checked as any URL the daemon reaches is. See `WardrikDaemon.Egress`.
    * The agent's org must use the API. See `WardrikDaemon.Config.Orgs`.

  See `WardrikDaemon.Config.Rest` and `WardrikRest`.
  """

  @behaviour Wardrik.Capability

  use GenServer

  alias Wardrik.Reason
  alias WardrikDaemon.Config
  alias WardrikDaemon.Config.Orgs
  alias WardrikDaemon.Config.Rest, as: Entry
  alias WardrikDaemon.Owners

  require Logger

  @readers %{discovery: WardrikRest.Discovery, openapi: WardrikRest.OpenAPI}

  @retry :timer.minutes(1)

  @doc "Returns the name the APIs are held under for `wardrik`, as `MyWardrik.Rest`."
  @spec name(atom()) :: atom()
  def name(wardrik), do: Module.concat(wardrik, Rest)

  @doc "Returns each API by name, as Wardrik's `:capabilities` option takes them."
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
    key = {__MODULE__, rest, name}

    with :reading <- :persistent_term.get(key, :reading) do
      :ok = GenServer.call(rest, :await_read, :infinity)
      :persistent_term.get(key, :unread)
    end
  end

  @doc """
  Starts the process that reads the APIs.

    * `:name` - what it's started under. See `name/1`.
    * `:apis` - `config.yaml`'s `rest`, as `WardrikDaemon.Config.Rest` reads it.
    * `:dir` - where a description's path is from.
    * `:egress` - checks each URL. See `WardrikDaemon.Egress`.
    * `:req_options` - merged into every request. `[]` unless set.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    opts = Keyword.validate!(opts, [:name, :apis, :dir, :egress, req_options: []])
    GenServer.start_link(__MODULE__, Map.new(opts), name: opts[:name])
  end

  @impl GenServer
  def init(settings), do: {:ok, settings, {:continue, {:read, settings.apis}}}

  @impl GenServer
  def handle_continue({:read, apis}, settings), do: read(apis, settings)

  @impl GenServer
  def handle_info({:read, apis}, settings), do: read(apis, settings)

  @impl GenServer
  def handle_call(:await_read, _from, settings), do: {:reply, :ok, settings}

  defp read(apis, settings) do
    case Enum.reject(apis, &read?(&1, settings)) do
      [] -> :ok
      unread -> Process.send_after(self(), {:read, unread}, @retry)
    end

    {:noreply, settings, :hibernate}
  end

  defp read?({name, entry}, settings) do
    key = {__MODULE__, settings.name, name}

    case load(settings, name, entry) do
      {:ok, api} ->
        :persistent_term.put(key, api)
        true

      {:error, reason} ->
        Logger.warning("rest.#{name} isn't read: #{reason} It's read again in a minute.")
        mark_unread(key)
        false
    end
  end

  defp mark_unread(key) do
    if :persistent_term.get(key, :reading) == :reading,
      do: :persistent_term.put(key, :unread)
  end

  defp load(settings, name, %Entry{} = entry) do
    opts =
      [name: name, egress: settings.egress, req_options: settings.req_options] ++ entry.options

    with {:ok, source} <- describe(settings, entry), do: WardrikRest.API.load(source, opts)
  end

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
