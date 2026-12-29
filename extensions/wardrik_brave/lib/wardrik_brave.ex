defmodule WardrikBrave do
  @moduledoc """
  Lets your agents search the web. An agent gets the tool `web_search`, which returns the pages
  that match a query with the passages that matter, so that the model can answer from them.

  The searches use Brave's LLM Context API, so you need an API key from Brave. Start
  `WardrikBrave` beside your runtime, and list it as a capability. A capability is a named set of
  tools that an agent's definition can ask for: see [Define
  agents](https://hexdocs.pm/wardrik/definitions.html).

      children = [
        {WardrikBrave, name: MyApp.Brave, api_key: System.fetch_env!("BRAVE_API_KEY")},
        {MyApp.AgentRuntime, capabilities: [web_search: {WardrikBrave, brave: MyApp.Brave}]}
      ]

      Wardrik.Agent.define(scope, "agt_triage",
        model: "anthropic:claude-haiku-4-5",
        tools: ["web_search"]
      )

  If you use `WardrikCore` without Wardrik, put the same entry in the agent's `:capabilities`.

    * Each search uses `BRAVE_API_KEY` from the agent's `Wardrik.Keys` first, then `:api_key`.
    * Without a process, give the options inline: `{WardrikBrave, []}`.
    * The tool is `open_world`: anyone could have written the pages it finds.

  `WardrikBrave` is also a `Wardrik.Search` backend. To give the tool a description of your own, or to
  swap Brave for another provider later, offer it through `Wardrik.Search`:

      web_search:
        {Wardrik.Search,
         name: "web_search",
         description: "Search the web for news about our market.",
         backend: {WardrikBrave, brave: MyApp.Brave}}

  ## Options

  Given to `start_link/1`, or inline in place of `:brave`:

    * `:api_key` - the key to use when the agent's keys hold none.
    * `:req_options` - merged into every request. `[]` unless set.
    * `:base_url` - `"https://api.search.brave.com"` unless set.
    * `:key_help` - how to give it a key, in your app's words, such as `"Set BRAVE_API_KEY."`. While
      there's no key, the tool's description and its error say it.
  """

  @behaviour Wardrik.Capability
  @behaviour Wardrik.Search

  use GenServer

  alias WardrikBrave.Client

  @description """
  Search the web and get back the passages that bear on your query from the pages found, ready to read, not a list of links.

  Use it for anything you'd otherwise guess at: current facts, real companies and their prices, numbers, recent events, anything after your training. Prefer one specific query per thing you need over one broad query covering several.

  Answers each source's URL, title, passages, and the page's date where it's known. No results means nothing relevant was found, not that the search failed.
  """

  @settings [
    api_key: nil,
    req_options: [],
    base_url: "https://api.search.brave.com",
    key_help: nil
  ]

  @doc "Starts a process holding the search options under `:name`."
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    opts = Keyword.validate!(opts, [:name | @settings])

    GenServer.start_link(__MODULE__, opts, name: Keyword.fetch!(opts, :name))
  end

  @impl Wardrik.Capability
  def tools(context, opts) do
    Wardrik.Search.tools(context,
      name: "web_search",
      description: @description,
      backend: {__MODULE__, opts}
    )
  end

  @impl Wardrik.Search
  def search(request, opts) do
    opts
    |> source()
    |> read_settings(request.context)
    |> Client.search(request)
  end

  @impl Wardrik.Search
  def check(context, opts) do
    opts
    |> source()
    |> read_settings(context)
    |> Client.check()
  end

  defp read_settings(source, nil), do: settings(source)

  defp read_settings(source, context) do
    settings = settings(source)

    case Wardrik.Keys.fetch(context, "BRAVE_API_KEY") do
      {:ok, key} -> %{settings | api_key: key}
      {:error, _none} -> settings
    end
  end

  defp source(opts) do
    case Keyword.fetch(opts, :brave) do
      {:ok, brave} ->
        brave

      :error ->
        opts
        |> Keyword.validate!(@settings)
        |> Map.new()
    end
  end

  @doc "Returns the settings started under `brave`, or `brave` itself if it's a map."
  @spec settings(atom() | map()) :: map()
  def settings(%{} = settings), do: settings

  def settings(brave) do
    [{:settings, settings}] = :ets.lookup(brave, :settings)
    settings
  rescue
    ArgumentError ->
      reraise ArgumentError,
              "#{inspect(brave)} isn't started. Add {WardrikBrave, name: #{inspect(brave)}, api_key: key} to your supervision tree.",
              __STACKTRACE__
  end

  @impl GenServer
  def init(opts) do
    name = Keyword.fetch!(opts, :name)
    table = :ets.new(name, [:named_table, :protected, read_concurrency: true])

    true = :ets.insert(table, {:settings, Map.new(Keyword.delete(opts, :name))})
    {:ok, table}
  end
end
