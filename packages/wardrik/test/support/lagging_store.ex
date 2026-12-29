defmodule Wardrik.Test.LaggingStore do
  @moduledoc """
  An ETS store whose copy of the events lags behind: the first `lookup/2` of an event finds
  nothing, as on a node that hasn't received another node's write yet.
  """

  @behaviour Wardrik.Store.Adapter

  alias Wardrik.Store.ETS

  @doc "Builds a store over `Wardrik.Store.ETS` named `name`."
  def new(name), do: Wardrik.Store.new(__MODULE__, name)

  @impl true
  def child_spec(name), do: ETS.child_spec(name)

  @impl true
  def put(name, path, value, opts), do: ETS.put(name, path, value, opts)

  @impl true
  def delete(name, path, opts), do: ETS.delete(name, path, opts)

  @impl true
  def lookup(name, path) do
    found = ETS.lookup(name, path)
    if found != nil and event?(path) and first_read?(name, path), do: nil, else: found
  end

  @impl true
  def keys(name, prefix), do: ETS.keys(name, prefix)

  defp event?(path), do: path =~ "wardrik_events:events/"

  defp first_read?(name, path),
    do: match?({:ok, _vsn}, ETS.put(name, "read/" <> path, "true", if_vsn: nil))
end
