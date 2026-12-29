defmodule Wardrik.Workspace.Spec do
  @moduledoc """
  The files that an agent's file tools can reach: the `:store` that holds them, the agent's `:own`
  tree, and the `:shared` trees.

  `Wardrik.Workspace.Tools` works from it. A `Wardrik.Workspace.Mount` is one tree of files.
  [Agent files](files.md) introduces workspaces.
  """

  alias Wardrik.Workspace.Mount
  alias Wardrik.Workspace.Path

  @enforce_keys [:store, :own]
  defstruct [:store, :own, shared: []]

  @type t() :: %__MODULE__{store: Wardrik.Store.t(), own: Mount.t(), shared: [Mount.t()]}

  @doc "Builds a spec from `Wardrik.Workspace`'s options: `:store`, `:tree` and `:shared`."
  @spec new(keyword()) :: t()
  def new(opts) do
    %__MODULE__{
      store: Keyword.fetch!(opts, :store),
      own: %Mount{tree: Keyword.fetch!(opts, :tree)},
      shared: Keyword.get(opts, :shared, [])
    }
  end

  @doc "Returns the mount `path` is in and the path within its tree, or `{:error, reason}`."
  @spec resolve(t(), term()) :: {:ok, Mount.t(), String.t()} | {:error, String.t()}
  def resolve(spec, path) do
    with {:ok, path} <- Path.normalize(path), do: mount(spec, path)
  end

  @doc "Returns the path that the agent sees for `path`, prefixed with `shared/<name>/` for a shared mount."
  @spec format_path(Mount.t(), String.t()) :: String.t()
  def format_path(%Mount{name: nil}, path), do: path
  def format_path(%Mount{name: name}, path), do: "shared/#{name}/#{path}"

  @doc "Returns every mount the spec reaches, its own first."
  @spec mounts(t()) :: [Mount.t()]
  def mounts(%__MODULE__{own: own, shared: shared}), do: [own | shared]

  defp mount(spec, "shared/" <> rest) do
    [name | path] = String.split(rest, "/", parts: 2)

    case {Enum.find(spec.shared, &(&1.name == name)), path} do
      {%Mount{} = mount, [path]} -> {:ok, mount, path}
      _unshared -> {:error, "nothing is shared with you as shared/#{name}"}
    end
  end

  defp mount(spec, path), do: {:ok, spec.own, path}
end
