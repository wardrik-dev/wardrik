defmodule Wardrik.Test.AwakeStore do
  @moduledoc "An ETS store that tells a process which prefixes were listed, and by which callback."

  @behaviour Wardrik.Store.Adapter

  alias Wardrik.Store.ETS

  @doc "Builds a store over `Wardrik.Store.ETS` named `name`, which tells `pid`."
  def new(name, pid), do: Wardrik.Store.new(__MODULE__, {name, pid})

  @impl true
  def child_spec({name, _pid}), do: ETS.child_spec(name)

  @impl true
  def put({name, _pid}, path, value, opts), do: ETS.put(name, path, value, opts)

  @impl true
  def lookup({name, _pid}, path), do: ETS.lookup(name, path)

  @impl true
  def delete({name, _pid}, path, opts), do: ETS.delete(name, path, opts)

  @impl true
  def keys({name, _pid}, prefix), do: ETS.keys(name, prefix)

  @impl true
  def versions({name, pid}, prefix) do
    send(pid, {:versions, prefix})
    ETS.versions(name, prefix)
  end

  @impl true
  def awake_versions({name, pid}, prefix) do
    send(pid, {:awake_versions, prefix})
    ETS.versions(name, prefix)
  end
end
