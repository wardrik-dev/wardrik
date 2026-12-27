defmodule Wardrik.Sink.Cast do
  @moduledoc false

  @behaviour Wardrik.Sink

  @impl Wardrik.Sink
  def handle_event(%Wardrik.Event{type: type} = event, opts) do
    types = Keyword.fetch!(opts, :types)
    server = Keyword.fetch!(opts, :server)
    if type in types, do: GenServer.cast(server, {:event, event})
  end
end
