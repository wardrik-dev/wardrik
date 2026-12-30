defmodule Wardrik.Workspace.Files do
  @moduledoc """
  Stores trees of files in a `Wardrik.Store`, each file with its own version.

  [Agent files](files.md) introduces workspaces.

      {:ok, version} =
        Wardrik.Workspace.Files.write(store,
          tree: "agents/agt_triage",
          path: "notes.md",
          file: %Wardrik.Workspace.File{content: "Hi"},
          version: nil
        )

    * `version: nil` writes only where no file is. A version writes only over that version.
      Otherwise you get `{:error, :conflict}`.
    * Tree names are opaque: `shared/acme` doesn't contain `shared/acme/runbooks`.
  """

  alias Wardrik.Workspace.File

  @typedoc "A file's version, in the text that the model is shown."
  @type version() :: String.t()

  @doc """
  Returns the file at `:path` in `:tree`, with its version, or `:none`.

      Wardrik.Workspace.Files.read(store, tree: "agents/agt_triage", path: "notes.md")
  """
  @spec read(Wardrik.Store.t(), tree: String.t(), path: String.t()) ::
          {:ok, File.t(), version()} | :none
  def read(store, args) do
    scoped = scope_store(store)

    case Wardrik.Store.lookup(scoped, key(args)) do
      {%File{} = file, vsn} -> {:ok, file, version(vsn)}
      nil -> :none
    end
  end

  @doc "Writes `:file` at `:path` in `:tree`, over `:version`, or returns `{:error, :conflict}`."
  @spec write(Wardrik.Store.t(),
          tree: String.t(),
          path: String.t(),
          file: File.t(),
          version: version() | nil
        ) :: {:ok, version()} | {:error, :conflict | term()}
  def write(store, args) do
    %File{} = file = Keyword.fetch!(args, :file)

    with {:ok, vsn} <- vsn(Keyword.fetch!(args, :version)),
         scoped = scope_store(store),
         {:ok, written} <- Wardrik.Store.put(scoped, key(args), file, if_vsn: vsn),
         do: {:ok, version(written)}
  end

  @doc """
  Deletes the file at `:path` in `:tree`. Returns `{:error, :conflict}` unless it's still at
  `:version`.
  """
  @spec delete(Wardrik.Store.t(), tree: String.t(), path: String.t(), version: version()) ::
          :ok | {:error, :conflict | term()}
  def delete(store, args) do
    with {:ok, vsn} <- vsn(Keyword.fetch!(args, :version)) do
      store
      |> scope_store()
      |> Wardrik.Store.delete(key(args), if_vsn: vsn)
    end
  end

  @doc "Deletes every file in `tree`, whatever its version."
  @spec delete_tree(Wardrik.Store.t(), String.t()) :: :ok | {:error, term()}
  def delete_tree(store, tree) do
    scoped = scope_store(store)

    store
    |> paths(tree)
    |> Enum.map(&Wardrik.Store.delete(scoped, key(tree: tree, path: &1)))
    |> Enum.find(:ok, &(&1 != :ok))
  end

  @doc "Deletes every file in the trees whose names start with `prefix`."
  @spec delete_trees(Wardrik.Store.t(), String.t()) :: :ok | {:error, term()}
  def delete_trees(store, prefix) do
    scoped = scope_store(store)

    scoped
    |> Wardrik.Store.keys(prefix)
    |> Enum.map(&Wardrik.Store.delete(scoped, &1))
    |> Enum.find(:ok, &(&1 != :ok))
  end

  @doc "Returns the tree and the path of every file in the trees whose names start with `prefix`."
  @spec list_paths(Wardrik.Store.t(), String.t()) :: [{String.t(), String.t()}]
  def list_paths(store, prefix) do
    keys =
      store
      |> scope_store()
      |> Wardrik.Store.keys(prefix)

    for key <- keys do
      [tree, path] = String.split(key, "//", parts: 2)
      {tree, path}
    end
  end

  @doc "Returns every path in `tree`."
  @spec paths(Wardrik.Store.t(), String.t()) :: [String.t()]
  def paths(store, tree) do
    prefix = tree <> "//"

    scoped = scope_store(store)

    for key <- Wardrik.Store.keys(scoped, prefix),
        do: String.replace_prefix(key, prefix, "")
  end

  @doc "Returns every file in `tree`, with its path and version."
  @spec list(Wardrik.Store.t(), String.t()) :: [{String.t(), File.t(), version()}]
  def list(store, tree) do
    prefix = tree <> "//"
    scoped = scope_store(store)

    for {key, file, vsn} <- Wardrik.Store.entries(scoped, prefix),
        do: {String.replace_prefix(key, prefix, ""), file, version(vsn)}
  end

  defp scope_store(store),
    do: Wardrik.Store.scope(store, "wardrik_workspace", format: File)

  defp key(args), do: Keyword.fetch!(args, :tree) <> "//" <> Keyword.fetch!(args, :path)

  defp version(vsn) do
    vsn
    |> :erlang.term_to_binary()
    |> Base.url_encode64(padding: false)
  end

  defp vsn(nil), do: {:ok, nil}

  defp vsn(version) when is_binary(version) do
    case Base.url_decode64(version, padding: false) do
      {:ok, binary} -> term(binary)
      :error -> {:error, :conflict}
    end
  end

  defp term(binary) do
    {:ok, :erlang.binary_to_term(binary, [:safe])}
  rescue
    ArgumentError -> {:error, :conflict}
  end
end
