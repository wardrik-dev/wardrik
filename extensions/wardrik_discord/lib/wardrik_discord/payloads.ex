defmodule WardrikDiscord.Payloads do
  @moduledoc """
  Keeps what a button carries, under a short key that goes in the button's `custom_id`.

  Discord gives a button's `custom_id` only 100 characters: too few for an agent's ID, a
  conversation's ID and a call's ID together. The payload is kept in the channel's store, under
  the channel's name, and read back when the button is pressed.
  """

  alias Wardrik.Chat.Workspace

  @doc "Keeps `payload`, a map that JSON can hold, and returns its key."
  @spec put(Workspace.t(), map()) :: String.t()
  def put(%Workspace{channel: channel} = workspace, payload) do
    key =
      12
      |> :crypto.strong_rand_bytes()
      |> Base.url_encode64(padding: false)

    {:ok, _vsn} = Wardrik.Store.put(channel.store, store_key(workspace, key), payload)
    key
  end

  @doc "Returns the payload kept under `key`, or `:error` if there's none."
  @spec fetch(Workspace.t(), String.t()) :: {:ok, map()} | :error
  def fetch(%Workspace{channel: channel} = workspace, key) do
    case Wardrik.Store.get(channel.store, store_key(workspace, key)) do
      %{} = payload -> {:ok, payload}
      nil -> :error
    end
  end

  @doc "Forgets the payload kept under `key`, such as once a call is decided."
  @spec delete(Workspace.t(), String.t()) :: :ok
  def delete(%Workspace{channel: channel} = workspace, key),
    do: Wardrik.Store.delete(channel.store, store_key(workspace, key))

  defp store_key(%Workspace{channel: channel, installation: installation}, key),
    do: Enum.join(["buttons", channel.name, installation.workspace, key], "/")
end
