defmodule Wardrik.Workspace.Mounts do
  @moduledoc """
  Gives a conversation the trees that depend on who reads the conversation.

  An agent's conversations share its workspace. A module with this behaviour adds the trees that
  only some of the conversations may read, such as the digests of one person's private
  conversations. The file tools ask for them each time that a tool runs, so a tree that a
  conversation doesn't get is one that no tool in the conversation can reach.

  `Wardrik.Workspace` takes the module as its `:mounts` option, a `{module, opts}` tuple, and
  [Agent files](files.md) introduces workspaces. This module is the default, and it adds no trees.
  """

  alias Wardrik.Context
  alias Wardrik.Workspace.Mount

  @doc "Returns the trees to add for the conversation that `context` belongs to."
  @callback list(Context.t(), opts :: term()) :: [Mount.t()]

  @doc "Adds no trees: the default `:mounts`."
  @spec list(Context.t(), term()) :: [Mount.t()]
  def list(_context, _opts), do: []
end
