defmodule Wardrik.Workspace do
  @moduledoc """
  File tools for agents, kept in a `Wardrik.Store`.

  Application integration fragment. Start the required processes before calling these functions.
  See the [package README](https://hexdocs.pm/wardrik) for complete setup.

      WardrikCore.start_agent(
        agent_id: "agt_triage",
        model: "anthropic:claude-haiku-4-5",
        capabilities: [{Wardrik.Workspace, store: store, tree: "agents/agt_triage"}]
      )

  Gives `read_file`, `write_file`, `edit_file`, `list_files`, `search_files` and `delete_file`.
  See `Wardrik.Workspace.Tools`.

  ## Options

    * `:store` - required. The `Wardrik.Store` the files are kept in.
    * `:tree` - required. The agent's own tree.
    * `:shared` - `Wardrik.Workspace.Mount`s for trees shared with the agent. `[]` unless set.
  """

  @behaviour Wardrik.Capability

  alias Wardrik.Context
  alias Wardrik.Workspace.Files
  alias Wardrik.Workspace.Spec

  @impl Wardrik.Capability
  def tools(_context, opts) do
    opts
    |> Spec.new()
    |> Wardrik.Workspace.Tools.build()
  end

  @doc """
  Returns the file at `path` as the agent's file tools reach it: its own, or in a tree shared
  with it as `shared/<name>/...`. Reads where this capability's entry in `context.capabilities`
  points.

      {:ok, file} = Wardrik.Workspace.read(context, "skills/triage.lua")

  Returns `{:error, message}` for a path that isn't there, and for an agent without files.
  """
  @spec read(Context.t(), String.t()) :: {:ok, Wardrik.Workspace.File.t()} | {:error, String.t()}
  def read(%Context{capabilities: capabilities}, path) do
    with {:ok, spec} <- find_spec(capabilities),
         {:ok, mount, inner} <- Spec.resolve(spec, path) do
      spec.store
      |> Files.read(tree: mount.tree, path: inner)
      |> to_file(path)
    end
  end

  defp find_spec(capabilities) do
    capabilities
    |> Enum.map(&Context.entry/1)
    |> List.keyfind(__MODULE__, 0)
    |> spec()
  end

  defp spec({__MODULE__, opts}), do: {:ok, Spec.new(opts)}
  defp spec(nil), do: {:error, "this agent has no files"}

  defp to_file({:ok, file, _version}, _path), do: {:ok, file}
  defp to_file(:none, path), do: {:error, "#{path} isn't there"}
end
