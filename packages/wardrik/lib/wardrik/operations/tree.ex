defmodule Wardrik.Operations.Tree do
  @moduledoc false

  # A tree of files that people and apps read and write: an agent's workspace, or an owner's
  # knowledge. `name` is the tree's name in the store, and `title` is what errors call it.

  alias Wardrik.Error
  alias Wardrik.Workspace.File
  alias Wardrik.Workspace.Files
  alias Wardrik.Workspace.Path
  alias Wardrik.Workspace.Search

  @max_bytes 4 * 1024 * 1024

  @enforce_keys [:store, :name, :title]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{store: Wardrik.Store.t(), name: String.t(), title: String.t()}
  @type entry() :: {String.t(), File.t(), String.t()}

  @doc "Lists the files that the input's `glob` matches, or all of them."
  @spec list(t(), map()) :: [entry()]
  def list(%{store: store, name: name}, input) do
    glob = Map.get(input, "glob", "**")

    store
    |> Files.list(name)
    |> Enum.filter(fn {path, _file, _version} -> Path.match?(glob, path) end)
  end

  @doc "Finds the files that best answer the input's `query` in plain words, best first."
  @spec search(t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def search(tree, %{"query" => query} = input) do
    files = for {path, file, _version} <- list(tree, input), do: {path, file}

    case Search.search(files, query, limit: Map.get(input, "limit", 5)) do
      {:ok, hits} -> {:ok, %{"hits" => Enum.map(hits, &Search.json/1)}}
      {:error, why} -> {:error, Error.new(:invalid_request, why <> ".")}
    end
  end

  @doc "Returns the file at `path`, with its normalized path and its version."
  @spec fetch(t(), String.t()) :: {:ok, entry()} | {:error, Error.t()}
  def fetch(tree, path) do
    with {:ok, path} <- normalize(path), do: find(tree, path)
  end

  defp find(tree, path) do
    case Files.read(tree.store, tree: tree.name, path: path) do
      {:ok, file, version} -> {:ok, {path, file, version}}
      :none -> {:error, Error.new(:not_found, "#{tree.title} has no file #{path}.")}
    end
  end

  @doc "Writes `file` at the input's `path`, over its `version` if given, or over whatever is there."
  @spec write(t(), map(), File.t()) :: {:ok, entry()} | {:error, Error.t()}
  def write(tree, %{"path" => path} = input, file) do
    with {:ok, path} <- normalize(path),
         :ok <- check_size(file.content),
         {:ok, version} <- write_over(tree, {path, file}, input["version"]),
         do: {:ok, {path, file, version}}
  end

  defp write_over(tree, {path, file}, version) do
    version = version || read_version(tree, path)

    case Files.write(tree.store, tree: tree.name, path: path, file: file, version: version) do
      {:ok, version} -> {:ok, version}
      {:error, :conflict} -> {:error, build_conflict(tree, path)}
    end
  end

  defp read_version(tree, path) do
    case Files.read(tree.store, tree: tree.name, path: path) do
      {:ok, _file, version} -> version
      :none -> nil
    end
  end

  @doc "Deletes the file at `path`, and returns its normalized path."
  @spec delete(t(), String.t()) :: {:ok, String.t()} | {:error, Error.t()}
  def delete(tree, path) do
    with {:ok, {path, _file, version}} <- fetch(tree, path) do
      case Files.delete(tree.store, tree: tree.name, path: path, version: version) do
        :ok -> {:ok, path}
        {:error, :conflict} -> {:error, build_conflict(tree, path)}
      end
    end
  end

  @doc "Returns a file as JSON, without its content."
  @spec describe(entry()) :: map()
  def describe({path, file, version}) do
    %{
      "path" => path,
      "version" => version,
      "bytes" => byte_size(file.content),
      "by" => file.by,
      "at" => DateTime.to_iso8601(file.at),
      "labels" => File.labels(file)
    }
  end

  defp normalize(path) do
    case Path.normalize(path) do
      {:ok, path} -> {:ok, path}
      {:error, reason} -> {:error, Error.new(:invalid_request, reason <> ".")}
    end
  end

  defp check_size(content) when byte_size(content) <= @max_bytes, do: :ok
  defp check_size(_content), do: {:error, Error.new(:invalid_request, "A file is at most 4 MiB.")}

  defp build_conflict(tree, path),
    do:
      Error.new(
        :conflict,
        "#{tree.title}'s file #{path} changed since it was read. Read it again."
      )
end
