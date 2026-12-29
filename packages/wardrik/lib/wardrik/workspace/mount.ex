defmodule Wardrik.Workspace.Mount do
  @moduledoc """
  A tree an agent sees.

  A `Wardrik.Workspace.Spec` holds an agent's mounts, and [Agent files](files.md) introduces
  workspaces.

    * `:tree` - the tree's name in the store.
    * `:name` - the name of the directory it's shown in, `shared/<name>/`. `nil` for the agent's
      own tree.
    * `:mode` - `:write`, or `:read` for read only. `:write` unless set.
  """

  @enforce_keys [:tree]
  defstruct [:name, :tree, mode: :write]

  @type t() :: %__MODULE__{name: String.t() | nil, tree: String.t(), mode: :read | :write}
end
