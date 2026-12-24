defmodule WardrikDiscord.Gateway.Frame do
  @moduledoc """
  Reads and writes the gateway's JSON frames.

  | Opcode | Frame          | Read as                                |
  | ------ | -------------- | -------------------------------------- |
  | 0      | Dispatch       | `{:dispatch, type, data, sequence}`    |
  | 1      | Heartbeat      | `:heartbeat`, to answer at once        |
  | 7      | Reconnect      | `:reconnect`                           |
  | 9      | Invalid Session| `{:invalid_session, resumable?}`       |
  | 10     | Hello          | `{:hello, heartbeat_interval}`         |
  | 11     | Heartbeat ACK  | `:ack`                                 |
  """

  alias WardrikDiscord.Gateway.Session

  @fatal [4004, 4010, 4011, 4012, 4013, 4014]

  @doc "Reads a text frame from the gateway."
  @spec read(String.t()) ::
          {:dispatch, String.t(), term(), integer()}
          | :heartbeat
          | :reconnect
          | {:invalid_session, boolean()}
          | {:hello, pos_integer()}
          | :ack
          | :ignore
  def read(text) do
    case JSON.decode(text) do
      {:ok, frame} -> read_frame(frame)
      {:error, _unreadable} -> :ignore
    end
  end

  defp read_frame(%{"op" => 0, "t" => type, "d" => data, "s" => sequence}),
    do: {:dispatch, type, data, sequence}

  defp read_frame(%{"op" => 1}), do: :heartbeat
  defp read_frame(%{"op" => 7}), do: :reconnect
  defp read_frame(%{"op" => 9, "d" => resumable?}), do: {:invalid_session, resumable? == true}

  defp read_frame(%{"op" => 10, "d" => %{"heartbeat_interval" => interval}}),
    do: {:hello, interval}

  defp read_frame(%{"op" => 11}), do: :ack
  defp read_frame(_frame), do: :ignore

  @doc "Returns a heartbeat carrying the last `sequence` taken, or `nil` before any."
  @spec heartbeat(integer() | nil) :: {:text, String.t()}
  def heartbeat(sequence), do: encode(1, sequence)

  @doc "Returns the frame that starts a new session with `token` and `intents`."
  @spec identify(String.t(), non_neg_integer()) :: {:text, String.t()}
  def identify(token, intents),
    do:
      encode(2, %{
        token: token,
        intents: intents,
        properties: %{os: os(), browser: "elixir", device: "elixir"}
      })

  @doc "Returns the frame that resumes `session` with `token`."
  @spec resume(String.t(), Session.t()) :: {:text, String.t()}
  def resume(token, %Session{id: id, sequence: sequence}),
    do: encode(6, %{token: token, session_id: id, seq: sequence})

  @doc """
  Returns whether the gateway closed with a code that a new connection would meet again, such as
  `4004` for a token it refused or `4014` for intents the app may not use.
  """
  @spec fatal?(term()) :: boolean()
  def fatal?({:remote, code, _message}), do: code in @fatal
  def fatal?(_reason), do: false

  @doc "Returns the gateway's URL for a connection, from the URL Discord gives."
  @spec url(String.t()) :: String.t()
  def url(base), do: String.trim_trailing(base, "/") <> "/?v=10&encoding=json"

  defp encode(op, data), do: {:text, JSON.encode!(%{op: op, d: data})}

  defp os do
    {family, _name} = :os.type()
    Atom.to_string(family)
  end
end
