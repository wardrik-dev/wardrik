defmodule WardrikDaemon.SavedConfig do
  @moduledoc """
  Keeps the settings that people save on the dashboard's Settings page or through the HTTP API.

  They are a map with the keys of `config.yaml`. The daemon reads them with the file when it
  starts and when it reloads. They fill in what the file leaves out, so a setting in the file
  always wins.

      iex> saved = %{"agents" => %{"max_per_node" => 100, "max_cpu" => 90}}
      iex> WardrikDaemon.SavedConfig.fill(%{"agents" => %{"max_per_node" => 500}}, saved)
      %{"agents" => %{"max_per_node" => 500, "max_cpu" => 90}}

  A saved setting can't read a secret or an environment variable: `${NAME}` is plain text in it.
  See `WardrikDaemon.ConfigEditor` for the settings that can be saved.
  """

  alias Wardrik.Store

  @key "saved config"

  @typedoc "Settings as `config.yaml` nests them."
  @type settings() :: %{String.t() => term()}

  @doc "Returns the saved settings."
  @spec read(Store.t()) :: settings()
  def read(store), do: Store.get(store, @key) || %{}

  @doc "Saves `settings` in place of those saved before."
  @spec put(Store.t(), settings()) :: :ok
  def put(store, settings) do
    {:ok, _version} = Store.put(store, @key, settings)
    :ok
  end

  @doc "Adds the `saved` settings that `yaml` doesn't have, at every level."
  @spec fill(settings(), settings()) :: settings()
  def fill(yaml, saved) when is_map(yaml) and is_map(saved),
    do: Map.merge(saved, yaml, fn _key, saved, set -> fill(set, saved) end)

  def fill(yaml, _saved), do: yaml
end
