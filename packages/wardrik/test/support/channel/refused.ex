defmodule Wardrik.Test.Channel.Refused do
  @moduledoc "A channel that never starts."
  @behaviour Wardrik.Channel

  @impl Wardrik.Channel
  def child_spec(_opts), do: %{id: __MODULE__, start: {__MODULE__, :start_link, []}}

  @impl Wardrik.Channel
  def request(_request, _opts), do: %{status: 503, headers: %{}, body: ""}

  @doc "Refuses to start."
  @spec start_link() :: {:error, :refused}
  def start_link, do: {:error, :refused}
end
