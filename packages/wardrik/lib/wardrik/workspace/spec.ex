defmodule Wardrik.Workspace.Spec do
  @moduledoc """
  The files that an agent's file tools can reach: the `:store` that holds them, the agent's `:own`
  tree, the `:shared` trees, and the trees that `:mounts` adds for one conversation. `open/2` adds
  those to `:opened`.

  `Wardrik.Workspace.Tools` works from it. A `Wardrik.Workspace.Mount` is one tree of files.
  [Agent files](files.md) introduces workspaces.
  """

  alias Wardrik.Context
  alias Wardrik.Workspace.Mount
  alias Wardrik.Workspace.Mounts
  alias Wardrik.Workspace.Path

  @enforce_keys [:store, :own]
  defstruct [:store, :own, shared: [], mounts: {Mounts, []}, opened: []]

  @type t() :: %__MODULE__{
          store: Wardrik.Store.t(),
          own: Mount.t(),
          shared: [Mount.t()],
          mounts: {module(), term()},
          opened: [Mount.t()]
        }

  @doc "Builds a spec from `Wardrik.Workspace`'s options: `:store`, `:tree`, `:shared` and `:mounts`."
  @spec new(keyword()) :: t()
  def new(opts) do
    %__MODULE__{
      store: Keyword.fetch!(opts, :store),
      own: %Mount{tree: Keyword.fetch!(opts, :tree)},
      shared: Keyword.get(opts, :shared, []),
      mounts: Keyword.get(opts, :mounts, {Mounts, []})
    }
  end

  @doc "Adds the trees that the conversation of `context` may read. See `Wardrik.Workspace.Mounts`."
  @spec open(t(), Context.t()) :: t()
  def open(%__MODULE__{mounts: {module, opts}} = spec, context),
    do: %{spec | opened: module.list(context, opts)}

  @doc "Returns the mount `path` is in and the path within its tree, or `{:error, reason}`."
  @spec resolve(t(), term()) :: {:ok, Mount.t(), String.t()} | {:error, String.t()}
  def resolve(spec, path) do
    with {:ok, path} <- Path.normalize(path), do: mount(spec, path)
  end

  @doc """
  Returns the path that the agent sees for `path`. It starts with the mount's directory, such as
  `shared/<name>/`, unless the mount is the agent's own tree.
  """
  @spec format_path(Mount.t(), String.t()) :: String.t()
  def format_path(%Mount{name: nil}, path), do: path
  def format_path(%Mount{folder: folder, name: name}, path), do: "#{folder}/#{name}/#{path}"

  @doc "Returns every mount the spec reaches, its own first."
  @spec mounts(t()) :: [Mount.t()]
  def mounts(%__MODULE__{own: own, shared: shared, opened: opened}),
    do: [own | shared ++ opened]

  defp mount(spec, "shared/" <> rest) do
    [name | path] = String.split(rest, "/", parts: 2)

    case {Enum.find(spec.shared, &(&1.name == name)), path} do
      {%Mount{} = mount, [path]} -> {:ok, mount, path}
      _unshared -> {:error, "nothing is shared with you as shared/#{name}"}
    end
  end

  defp mount(spec, path) do
    case Enum.find(spec.opened, &String.starts_with?(path, format_path(&1, ""))) do
      nil -> {:ok, spec.own, path}
      mount -> {:ok, mount, String.replace_prefix(path, format_path(mount, ""), "")}
    end
  end
end
