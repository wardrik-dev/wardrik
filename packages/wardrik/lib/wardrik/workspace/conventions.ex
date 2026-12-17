defmodule Wardrik.Workspace.Conventions do
  @moduledoc """
  Middleware that adds the owners' shared conventions to the agent's instructions each turn.

    * It adds each owner's `AGENTS.md`, and says when to search the shared documents.
    * The files' labels, such as `"outside"`, are added to the turn.

  It takes the same options as `Wardrik.Workspace.Knowledge`.
  """

  @behaviour Wardrik.Middleware

  alias Wardrik.Context
  alias Wardrik.Workspace.File
  alias Wardrik.Workspace.Knowledge

  @impl Wardrik.Middleware
  def call(%Context{step: :turn, instructions: instructions} = context, next, opts) do
    files = read_conventions(opts)
    documents = Knowledge.list_documents(opts)
    context = Wardrik.Workspace.Context.label(context, Enum.flat_map(files, &labels/1))

    case next.(%{context | instructions: add(instructions, describe(files, documents))}) do
      {:ok, context} -> {:ok, %{context | instructions: instructions}}
      {:park, reason, context} -> {:park, reason, %{context | instructions: instructions}}
      {:error, reason} -> {:error, reason}
    end
  end

  def call(context, next, _opts), do: next.(context)

  defp read_conventions(opts) do
    for owner <- opts[:owners],
        {:ok, file, _version} <- [Knowledge.find(opts, owner, Knowledge.conventions())],
        do: {owner, file}
  end

  defp labels({_owner, file}), do: File.labels(file)

  defp add(instructions, nil), do: instructions
  defp add(nil, text), do: text
  defp add(instructions, text), do: instructions <> "\n\n" <> text

  defp describe([], []), do: nil

  defp describe(files, documents) do
    ["# Shared knowledge", describe_conventions(files), describe_documents(documents)]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
  end

  defp describe_conventions([]), do: nil

  defp describe_conventions(files) do
    shown =
      Enum.map_join(files, "\n\n", fn {owner, file} ->
        ~s(<file path="#{owner}/#{Knowledge.conventions()}">\n#{file.content}\n</file>)
      end)

    "Follow these conventions:\n\n" <> shown
  end

  defp describe_documents([]), do: nil

  defp describe_documents(_documents) do
    "Before you answer a question that the shared documents may cover, search them with knowledge_search, and read the ones you need with knowledge_read."
  end
end
