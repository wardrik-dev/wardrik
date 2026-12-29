defmodule WardrikDaemon.ConfigEditor do
  @moduledoc """
  Reads and saves the settings that people can change while the daemon runs: how much each node
  takes on, timeouts, the time zone, the model gateway, model endpoints, the defaults for agents, where computers run,
  where the files that agents share are kept, the services that answer tools for every agent, where events are posted, the orgs and what their
  agents get, and which agents' workspaces others mount.

      {:ok, %{"saved" => saved, "config" => _file}} = ConfigEditor.read(editor)
      saved = put_in(saved, ["agents"], %{"max_per_node" => 200})
      {:ok, _settings} = ConfigEditor.save(editor, scope, saved)

  Saving `defaults.notify` checks that each target that its routes name is a notify target that the
  deployment keeps, or a channel's room. Wardrik can't define an agent whose route names a target
  that doesn't exist.

  `WardrikDaemon.SavedConfig` keeps the settings, and `config.yaml` wins over them. Every node of the
  cluster applies a change to the settings under `models` while it runs. Any other change restarts
  Wardrik on every node, because Wardrik reads those settings as it starts.
  """

  alias Wardrik.Error
  alias Wardrik.Notify
  alias Wardrik.Operations.Changes
  alias Wardrik.Operations.NotifyTargets
  alias Wardrik.Owned
  alias Wardrik.Principal
  alias Wardrik.Scope
  alias WardrikDaemon.Config
  alias WardrikDaemon.Running
  alias WardrikDaemon.SavedConfig

  require Logger

  @reload_timeout :timer.seconds(30)

  @enforce_keys [:wardrik, :store, :dirs, :read_config]
  defstruct @enforce_keys

  @typedoc """
  The daemon's name, the store it keeps its settings in, its directories, and a function that reads
  `config.yaml` with the saved settings it's given.
  """
  @type t() :: %__MODULE__{
          wardrik: atom(),
          store: Wardrik.Store.t(),
          dirs: WardrikDaemon.Dirs.t(),
          read_config: (SavedConfig.settings() -> {:ok, Config.t()} | {:error, String.t()})
        }

  @doc """
  Returns the `"saved"` settings, and those that `"config"` sets, which `config.yaml` is. `"problem"`
  says why the daemon can't use the saved settings, and is there only when it can't. `"schema"` is
  `schema`, which describes the settings that `save/3` takes. `"config"` leaves out every key that
  `schema` doesn't describe, such as a token.
  """
  @spec read(t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def read(%__MODULE__{} = editor, schema) do
    with {:ok, yaml} <- read_file(editor.dirs) do
      saved = SavedConfig.read(editor.store)
      settings = %{"saved" => saved, "config" => take(yaml, schema), "schema" => schema}
      {:ok, add_problem(settings, editor.read_config.(saved))}
    end
  end

  @doc """
  Saves `settings` in place of those saved before, and has every node use them if they changed.
  Returns the settings in the shape of `read/2`'s answer.
  """
  @spec save(t(), Scope.t(), settings: SavedConfig.settings(), schema: map()) ::
          {:ok, map()} | {:error, Error.t()}
  def save(%__MODULE__{} = editor, %Scope{} = scope, opts) do
    settings = Keyword.fetch!(opts, :settings)
    schema = Keyword.fetch!(opts, :schema)
    changed = list_changes(SavedConfig.read(editor.store), settings, schema)

    with {:ok, config} <- check(editor, settings),
         :ok <- check_default_model(settings["defaults"], config),
         :ok <- check_default_notify(settings["defaults"], editor),
         :ok <- apply_changes(editor, scope, {settings, changed}),
         do: read(editor, schema)
  end

  defp list_paths(%{"properties" => properties}) do
    for {key, schema} <- properties, path <- list_paths(schema), do: [key | path]
  end

  defp list_paths(_setting), do: [[]]

  defp read_file(dirs) do
    with {:error, why} <- Config.read_yaml(dirs),
         do: {:error, Error.new(:conflict, "config.yaml #{why}")}
  end

  defp take(yaml, schema) do
    for path <- list_paths(schema),
        {:ok, value} <- [fetch(yaml, path)],
        reduce: %{} do
      settings ->
        described = take_described(value, find_schema(schema, path))
        put_in(settings, Enum.map(path, &Access.key(&1, %{})), described)
    end
  end

  defp find_schema(schema, path), do: Enum.reduce(path, schema, & &2["properties"][&1])

  defp take_described(value, %{"oneOf" => choices}) when is_map(value) do
    keys = Enum.flat_map(choices, &Map.keys(&1["properties"] || %{}))
    Map.take(value, keys)
  end

  defp take_described(value, _schema), do: value

  defp add_problem(settings, {:ok, _config}), do: settings
  defp add_problem(settings, {:error, why}), do: Map.put(settings, "problem", why)

  defp check(editor, settings) do
    with {:error, why} <- editor.read_config.(settings),
         do: {:error, Error.new(:invalid_request, "These settings don't work. #{why}")}
  end

  defp check_default_model(%{"model" => model}, config) do
    if Map.has_key?(config.endpoints, model) or match?({:ok, _model}, ReqLLM.model(model)),
      do: :ok,
      else:
        {:error,
         Error.new(
           :invalid_request,
           "#{model} isn't a model. Name a model as provider:model, such as " <>
             "anthropic:claude-haiku-4-5, or name one of the model endpoints."
         )}
  end

  defp check_default_model(_defaults, _config), do: :ok

  defp check_default_notify(%{"notify" => _routes} = defaults, editor) do
    {:ok, wardrik} = Wardrik.Instance.fetch(editor.wardrik)
    deployment = %Principal{id: Owned.deployment()}
    targets = NotifyTargets.list_reached(wardrik, deployment)
    Notify.check(wardrik, targets, defaults)
  end

  defp check_default_notify(_defaults, _editor), do: :ok

  defp list_changes(before, settings, schema) do
    for path <- list_paths(schema),
        fetch(before, path) != fetch(settings, path),
        do: Enum.join(path, ".")
  end

  defp fetch(setting, []), do: {:ok, setting}

  defp fetch(%{} = settings, [key | path]) when is_map_key(settings, key),
    do: fetch(settings[key], path)

  defp fetch(_settings, _path), do: :error

  defp apply_changes(_editor, _scope, {_settings, []}), do: :ok

  defp apply_changes(editor, scope, {settings, changed}) do
    {:ok, wardrik} = Wardrik.Instance.fetch(editor.wardrik)
    :ok = SavedConfig.put(editor.store, settings)

    Changes.record_deployment(%{scope | wardrik: wardrik},
      type: "config.saved",
      subject: "config",
      data: %{"config" => %{"changed" => changed}}
    )

    nodes = [node() | Node.list()]

    nodes
    |> :erpc.multicall(Running, :reload, [editor.wardrik], @reload_timeout)
    |> Enum.zip(nodes)
    |> Enum.each(&log_failure/1)
  end

  defp log_failure({{:ok, _problems}, _node}), do: :ok

  defp log_failure({{_class, reason}, node}) do
    Logger.warning(
      "#{node} didn't read the saved settings, and uses them once it restarts: #{inspect(reason)}"
    )
  end
end
