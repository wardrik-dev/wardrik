defmodule Wardrik.Operations.Files do
  @moduledoc false

  # Files in an agent's workspace, for people and apps. What they write carries no labels: it's
  # theirs, as the agent's definition is.

  alias Wardrik.Error
  alias Wardrik.Operations.Changes
  alias Wardrik.Operations.Snapshot
  alias Wardrik.Operations.Tree
  alias Wardrik.Scope
  alias Wardrik.Workspace.Agents
  alias Wardrik.Workspace.File

  @max_listed 500

  @doc "Lists the agent's files a glob matches, newest first."
  @spec list(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def list(%Scope{} = scope, input) do
    with {:ok, tree} <- find_tree(scope, input) do
      files =
        tree
        |> Tree.list(input)
        |> Enum.sort_by(fn {_path, file, _version} -> file.at end, {:desc, DateTime})
        |> Enum.take(@max_listed)

      {:ok, %{"files" => Enum.map(files, &Tree.describe/1)}}
    end
  end

  @doc "Finds the agent's files that best answer a query in plain words, best first."
  @spec memory_search(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def memory_search(%Scope{} = scope, input) do
    with {:ok, tree} <- find_tree(scope, input), do: Tree.search(tree, input)
  end

  @doc "Returns one of the agent's files, with its content."
  @spec read(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def read(%Scope{} = scope, %{"path" => path} = input) do
    with {:ok, tree} <- find_tree(scope, input),
         {:ok, {_path, file, _version} = entry} <- Tree.fetch(tree, path),
         do: {:ok, %{"file" => Tree.describe(entry), "content" => file.content}}
  end

  @doc "Writes one of the agent's files, over `version` if given, or over whatever is there."
  @spec put(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def put(%Scope{} = scope, %{"agent" => id, "content" => content} = input) do
    file = %File{content: content, by: scope.principal.id, at: DateTime.utc_now()}

    with {:ok, tree} <- find_tree(scope, input),
         {:ok, {path, _file, version} = entry} <- Tree.write(tree, input, file) do
      Changes.record(scope,
        type: "file.written",
        agent: id,
        data: %{"file" => %{"path" => path, "version" => version}}
      )

      {:ok, Tree.describe(entry)}
    end
  end

  @doc "Deletes one of the agent's files."
  @spec delete(Scope.t(), map()) :: {:ok, nil} | {:error, Error.t()}
  def delete(%Scope{} = scope, %{"agent" => id, "path" => path} = input) do
    with {:ok, tree} <- find_tree(scope, input),
         {:ok, path} <- Tree.delete(tree, path) do
      Changes.record(scope, type: "file.removed", agent: id, data: %{"file" => %{"path" => path}})
      {:ok, nil}
    end
  end

  defp find_tree(%{wardrik: wardrik}, %{"agent" => id}) do
    with :ok <- Snapshot.check_known(wardrik, {id, nil}),
         do: {:ok, %Tree{store: wardrik.store, name: Agents.tree(id), title: id}}
  end
end
