defmodule Wardrik.Operations.Knowledge do
  @moduledoc false

  # The files an owner shares with agents. Your resolver says which owners' files each agent
  # gets, through `Wardrik.Workspace.Knowledge`.

  alias Wardrik.Error
  alias Wardrik.Operations.Changes
  alias Wardrik.Operations.Tree
  alias Wardrik.Scope
  alias Wardrik.Workspace.File
  alias Wardrik.Workspace.Knowledge

  @doc "Lists the owner's files that a glob matches, by path."
  @spec list(Scope.t(), map()) :: {:ok, map()}
  def list(%Scope{} = scope, input) do
    files =
      scope
      |> build_tree(input)
      |> Tree.list(input)
      |> Enum.sort_by(fn {path, _file, _version} -> path end)

    {:ok, %{"files" => Enum.map(files, &Tree.describe/1)}}
  end

  @doc "Returns one of the owner's files, with its content."
  @spec read(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def read(%Scope{} = scope, %{"path" => path} = input) do
    tree = build_tree(scope, input)

    with {:ok, {_path, file, _version} = entry} <- Tree.fetch(tree, path),
         do: {:ok, %{"file" => Tree.describe(entry), "content" => file.content}}
  end

  @doc "Finds the owner's files that best answer a query in plain words, best first."
  @spec search(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def search(%Scope{} = scope, input) do
    scope
    |> build_tree(input)
    |> Tree.search(input)
  end

  @doc """
  Writes one of the owner's files, over `version` if given, or over whatever is there. A file an
  agent writes keeps the labels of what it had read.
  """
  @spec put(Scope.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def put(%Scope{} = scope, %{"owner" => owner, "content" => content} = input) do
    tree = build_tree(scope, input)

    file = %File{
      content: content,
      by: scope.principal.id,
      at: DateTime.utc_now(),
      labels: scope.labels
    }

    with :ok <- check_conventions(input),
         {:ok, {path, _file, version} = entry} <- Tree.write(tree, input, file) do
      change(scope, "knowledge.written", owner, %{"path" => path, "version" => version})
      {:ok, Tree.describe(entry)}
    end
  end

  @doc "Deletes one of the owner's files."
  @spec delete(Scope.t(), map()) :: {:ok, nil} | {:error, Error.t()}
  def delete(%Scope{} = scope, %{"owner" => owner, "path" => path} = input) do
    tree = build_tree(scope, input)

    with {:ok, path} <- Tree.delete(tree, path) do
      change(scope, "knowledge.removed", owner, %{"path" => path})
      {:ok, nil}
    end
  end

  defp build_tree(%{wardrik: wardrik}, %{"owner" => owner}),
    do: %Tree{store: wardrik.store, name: Knowledge.tree(owner), title: "#{owner}'s knowledge"}

  defp check_conventions(%{"path" => path, "content" => content}) do
    conventions = Knowledge.conventions()

    with {:ok, ^conventions} <- Wardrik.Workspace.Path.normalize(path),
         true <- byte_size(content) > Knowledge.max_conventions() do
      {:error,
       Error.new(
         :invalid_request,
         "#{conventions} is at most 4 KiB, because agents read it before every turn. Move the details to other files, which agents search."
       )}
    else
      _other -> :ok
    end
  end

  defp change(scope, type, owner, file),
    do:
      Changes.record_deployment(scope,
        type: type,
        subject: "knowledge/" <> file["path"],
        data: %{"file" => file, "owner" => owner}
      )
end
