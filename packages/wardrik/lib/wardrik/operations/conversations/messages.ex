defmodule Wardrik.Operations.Conversations.Messages do
  @moduledoc false

  @behaviour Wardrik.EventLog.View

  @impl Wardrik.EventLog.View
  def init(_opts), do: %{first: nil, last: nil}

  @impl Wardrik.EventLog.View
  def handle_event(%{"type" => "wardrik.message.created"} = event, %{first: nil}) do
    at = read_time(event)
    %{first: {at, event["data"]}, last: at}
  end

  def handle_event(%{"type" => "wardrik.message.created"} = event, messages),
    do: %{messages | last: read_time(event)}

  def handle_event(_event, messages), do: messages

  defp read_time(%{"time" => time}) do
    {:ok, at, _offset} = DateTime.from_iso8601(time)
    at
  end
end
