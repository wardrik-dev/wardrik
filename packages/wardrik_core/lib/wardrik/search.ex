defmodule Wardrik.Search do
  @moduledoc """
  Gives agents a search tool over anything that your app can search, such as your product catalog,
  your help pages or the web.

  You write a module that searches, and `Wardrik.Search` makes a tool of it that agents can call.
  If your app already has a function that searches, your module only needs to call it.
  [Tools](tools.md) introduces tools.

      defmodule MyApp.Catalog do
        @behaviour Wardrik.Search

        @impl true
        def search(request, _opts) do
          products = MyApp.Products.search(request.query, limit: request.count)
          {:ok, Enum.map(products, &%{"title" => &1.name, "snippets" => [&1.summary]})}
        end

        @impl true
        def check(_context, _opts), do: :ok
      end

  `Wardrik.Search` is a `Wardrik.Capability`, which is a named set of tools. Its options name the
  tool, and say what it searches:

      capabilities: [
        catalog_search:
          {Wardrik.Search,
           name: "catalog_search",
           description: "Search the products that we sell.",
           backend: {MyApp.Catalog, []},
           annotations: [open_world: false, labels: []]}
      ]

  To search the same thing with another provider, change `:backend`. The tool's name stays the same, so
  agents and policies don't change.

  The tool answers `%{"results" => results, "count" => count}`. It is read-only and idempotent, so a
  search that raises is tried again. A backend raises when a retry may help, such as after a rate limit,
  and returns `{:error, message}` when it doesn't. The agent reads the message.

  ## Options

    * `:name` - required. The tool's name, such as `"catalog_search"`.
    * `:description` - required. What the tool searches and when to use it, for the agent.
    * `:backend` - required. The module that searches and its options, as `{module, opts}`.
    * `:annotations` - changes to the tool's annotations. Unless you change them, the tool is
      `open_world` and has the label `outside`, because anyone could have written what it finds.
  """

  @behaviour Wardrik.Capability

  alias Wardrik.Context
  alias Wardrik.Search.Request

  @options [
    name: [type: :string, required: true],
    description: [type: :string, required: true],
    backend: [type: :mod_arg, required: true],
    annotations: [type: :keyword_list, default: []]
  ]

  @annotations [read_only: true, idempotent: true, open_world: true, labels: ["outside"]]

  @typedoc ~S"""
  What a search found: a JSON object with string keys. `"url"`, `"title"`, `"snippets"`, a list of
  passages, and `"age"`, the date in words, are the keys that agents know. A backend can add others.
  """
  @type result() :: %{String.t() => term()}

  @doc "Runs one search. `opts` are the backend's own."
  @callback search(Request.t(), opts :: term()) ::
              {:ok, [result()]} | {:error, String.t()}

  @doc """
  Says whether the backend has what it needs to search, such as a key. The tool's description ends with
  the message of an error. This runs each time the agent's tools are built, so it must be quick. The
  context is `nil` when the tool is built for no agent.
  """
  @callback check(Context.t() | nil, opts :: term()) :: :ok | {:error, String.t()}

  @impl Wardrik.Capability
  def tools(context, opts) do
    opts = NimbleOptions.validate!(opts, @options)
    {backend, backend_opts} = opts[:backend]
    ready = backend.check(context, backend_opts)

    [
      Wardrik.Tool.new!(
        name: opts[:name],
        description: describe(opts[:description], ready),
        schema: Request.schema(),
        run: fn args, context -> run(backend, backend_opts, args, context) end,
        annotations: Keyword.merge(@annotations, opts[:annotations])
      )
    ]
  end

  defp run(backend, opts, args, context) do
    with {:ok, request} <- Request.read(args, context),
         {:ok, results} <- backend.search(request, opts),
         do: {:ok, %{"results" => results, "count" => length(results)}}
  end

  defp describe(description, :ok), do: description
  defp describe(description, {:error, why}), do: description <> "\n" <> why
end
