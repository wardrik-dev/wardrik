defmodule WardrikTelegram.Payloads do
  @moduledoc """
  Keeps what a button carries, under a short key that goes in the button's `callback_data`.

  Telegram gives a button's `callback_data` only 64 bytes: too few for an agent's ID, a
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

  @doc """
  Keeps `payload` under `key`, in place of what was kept there. A button that's drawn again,
  such as on a surface that changes, keeps its payload under the same key, from `key_for/1`.
  """
  @spec put(Workspace.t(), String.t(), map()) :: :ok
  def put(%Workspace{channel: channel} = workspace, key, payload) do
    {:ok, _vsn} = Wardrik.Store.put(channel.store, store_key(workspace, key), payload)
    :ok
  end

  @doc """
  Returns a short key made from `parts`, the same for the same parts.

      WardrikTelegram.Payloads.key_for(["telegram.app.-100.7", "order", "fill"])
  """
  @spec key_for([String.t()]) :: String.t()
  def key_for(parts) do
    digest = :crypto.hash(:sha256, Enum.join(parts, "\n"))

    digest
    |> Base.url_encode64(padding: false)
    |> binary_part(0, 22)
  end

  @doc "Returns the payload kept under `key`, or `:error` if there's none."
  @spec fetch(Workspace.t(), String.t()) :: {:ok, map()} | :error
  def fetch(%Workspace{channel: channel} = workspace, key) do
    case Wardrik.Store.get(channel.store, store_key(workspace, key)) do
      %{} = payload -> {:ok, payload}
      nil -> :error
    end
  end

  @doc "Forgets the payload kept under `key`, for example once a call is decided."
  @spec delete(Workspace.t(), String.t()) :: :ok
  def delete(%Workspace{channel: channel} = workspace, key),
    do: Wardrik.Store.delete(channel.store, store_key(workspace, key))

  defp store_key(%Workspace{channel: channel, installation: installation}, key),
    do: Enum.join(["buttons", channel.name, installation.workspace, key], "/")
end
