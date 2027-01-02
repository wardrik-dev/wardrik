defmodule Wardrik.Workspace.Conventions do
  @moduledoc """
  Middleware that adds the owners' shared conventions to the agent's instructions each turn.

  [Agent files](files.md) introduces workspaces and shared files.

    * It adds each owner's `AGENTS.md`, and says when to search the shared documents.
    * The files' labels, such as `"outside"`, are added to the turn.

  It lists the shared documents once a turn, and passes the list to `Wardrik.Workspace.Knowledge`
  for the rest of the turn, so an agent's later steps in the turn don't list them again.

  It does the same for the step that writes a `Wardrik.Digest`, so that the digest's model call starts
  with the same instructions as the conversation's calls, and the provider can use its cache.

  It takes the same options as `Wardrik.Workspace.Knowledge`.
  """

  @behaviour Wardrik.Middleware

  alias Wardrik.Context
  alias Wardrik.Workspace.File
  alias Wardrik.Workspace.Knowledge

  @steps [:turn, {:step, "digest"}]

  @impl Wardrik.Middleware
  def call(%Context{step: step} = context, next, opts) when step in @steps do
    files = read_conventions(opts)
    documents = Knowledge.list_documents(opts)

    turn =
      context
      |> Wardrik.Workspace.Context.label(Enum.flat_map(files, &labels/1))
      |> pass_documents(opts, documents)

    case next.(%{turn | instructions: add(context.instructions, describe(files, documents))}) do
      {:ok, turn} -> {:ok, restore(turn, context)}
      {:park, reason, turn} -> {:park, reason, restore(turn, context)}
      {:error, reason} -> {:error, reason}
    end
  end

  def call(context, next, _opts), do: next.(context)

  defp read_conventions(opts) do
    for owner <- opts[:owners],
        {:ok, file, _version} <- [Knowledge.find(opts, owner, Knowledge.conventions())],
        do: {owner, file}
  end

  defp pass_documents(context, opts, documents) do
    capabilities =
      Enum.map(context.capabilities, fn
        {Knowledge, ^opts} -> {Knowledge, Keyword.put(opts, :documents, documents)}
        entry -> entry
      end)

    %{context | capabilities: capabilities}
  end

  defp restore(turn, context),
    do: %{turn | instructions: context.instructions, capabilities: context.capabilities}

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
