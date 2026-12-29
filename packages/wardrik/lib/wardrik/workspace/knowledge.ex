defmodule Wardrik.Workspace.Knowledge do
  @moduledoc """
  Gives an agent the knowledge its owners share: conventions to follow, and documents to search.

  [Agent files](files.md) introduces workspaces and shared files.

  Your resolver names the owners whose knowledge each agent gets:

      %Wardrik.Resolved{knowledge: ["acme", "deployment"]}

  People write an owner's knowledge with `Wardrik.Knowledge`. An agent can write it too, if its
  `tools` list `ops/knowledge.put` and your authorizer allows `knowledge.put`.

    * The agent reads each owner's `AGENTS.md` before every turn. See
      `Wardrik.Workspace.Conventions`.
    * `knowledge_search` finds the other files that best answer a question, and `knowledge_read`
      reads one. A file's path starts with its owner, such as `acme/refunds.md`.
    * A change reaches each agent on its next turn.
    * An agent whose owners have no files gets no tools and no added instructions.
    * The labels of the files an agent reads, such as `"outside"`, are added to its turn.
    * A definition with `knowledge: false` gets none of this.
  """

  @behaviour Wardrik.Capability

  alias Wardrik.Tool
  alias Wardrik.Workspace.File
  alias Wardrik.Workspace.Files
  alias Wardrik.Workspace.Search

  @conventions "AGENTS.md"
  @max_conventions 4 * 1024

  @doc "Returns the name of the file that agents read before every turn."
  @spec conventions() :: String.t()
  def conventions, do: @conventions

  @doc "Returns the most bytes the conventions file can have."
  @spec max_conventions() :: pos_integer()
  def max_conventions, do: @max_conventions

  @doc "Returns the tree that keeps `owner`'s knowledge."
  @spec tree(String.t()) :: String.t()
  def tree(owner), do: "knowledge/" <> URI.encode_www_form(owner)

  @impl Wardrik.Capability
  def tools(_context, opts) do
    case read_documents(opts) do
      [] -> []
      _documents -> [search(opts), read(opts)]
    end
  end

  @doc """
  Returns the owner and path of each file that agents search. `opts` takes `:store` and `:owners`.
  """
  @spec list_documents(keyword()) :: [{String.t(), String.t()}]
  def list_documents(opts) do
    for owner <- opts[:owners],
        path <- Files.paths(opts[:store], tree(owner)),
        path != @conventions,
        do: {owner, path}
  end

  @doc "Reads `owner`'s file at `path`, with its version. `opts` takes the `:store`."
  @spec find(keyword(), String.t(), String.t()) :: {:ok, File.t(), String.t()} | :none
  def find(opts, owner, path), do: Files.read(opts[:store], tree: tree(owner), path: path)

  defp read_documents(opts),
    do: Keyword.get_lazy(opts, :documents, fn -> list_documents(opts) end)

  defp search(opts) do
    Tool.new!(
      name: "knowledge_search",
      description:
        "Search the shared documents in plain words. Returns each matching document's path and best passage, best first. A document matches if it has any of the words, so use words it's likely to contain.",
      schema: [
        query: [type: :string, required: true, doc: "What to find, in plain words"],
        limit: [type: {:in, 1..20}, doc: "The most documents to return, 5 unless given"]
      ],
      run: fn args, _context -> handle_search(opts, args) end,
      annotations: [read_only: true, idempotent: true]
    )
  end

  defp read(opts) do
    Tool.new!(
      name: "knowledge_read",
      description: "Read a shared document whole, by the path knowledge_search returned.",
      schema: [path: [type: :string, required: true, doc: "The path, such as acme/refunds.md"]],
      run: fn args, _context -> handle_read(opts, args.path) end,
      annotations: [read_only: true, idempotent: true]
    )
  end

  defp handle_search(opts, %{query: query} = args) do
    files =
      for {owner, path} <- read_documents(opts),
          {:ok, file, _version} <- [find(opts, owner, path)],
          do: {owner <> "/" <> path, file}

    with {:ok, hits} <- Search.search(files, query, limit: Map.get(args, :limit, 5)),
         do:
           File.label_answer(
             %{"hits" => Enum.map(hits, &Search.json/1)},
             Enum.map(hits, & &1.file)
           )
  end

  defp handle_read(opts, path) do
    with {:ok, owner, inner} <- split(opts[:owners], path),
         {:ok, file, _version} <- find(opts, owner, inner) do
      File.label_answer(%{"path" => path, "content" => file.content}, [file])
    else
      :none ->
        {:error, "There's no shared document #{path}. Find its path with knowledge_search."}
    end
  end

  defp split(owners, path) do
    owners
    |> Enum.filter(&String.starts_with?(path, &1 <> "/"))
    |> Enum.max_by(&byte_size/1, fn -> nil end)
    |> split_after(path)
  end

  defp split_after(nil, _path), do: :none
  defp split_after(owner, path), do: {:ok, owner, String.replace_prefix(path, owner <> "/", "")}
end
