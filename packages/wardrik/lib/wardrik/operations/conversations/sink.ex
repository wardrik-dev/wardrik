defmodule Wardrik.Operations.Conversations.Sink do
  @moduledoc false

  @behaviour Wardrik.Sink

  @impl Wardrik.Sink
  def handle_event(
        %Wardrik.Event{type: "wardrik.message.created", conversation: id} = event,
        opts
      )
      when is_binary(id) do
    server = Keyword.fetch!(opts, :server)
    GenServer.cast(server, {:message, event})
  end

  def handle_event(_event, _opts), do: :ok
end
