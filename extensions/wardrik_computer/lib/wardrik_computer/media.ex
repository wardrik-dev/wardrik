defmodule WardrikComputer.Media do
  @moduledoc """
  An image or video to share: its file `name`, its media `type`, and its size in `bytes`.
  """

  @enforce_keys [:name, :type, :bytes]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{name: String.t(), type: String.t(), bytes: pos_integer()}

  @doc """
  Returns the media type of a file that starts with `start`, or `:error` if it isn't an image or
  video that browsers show.

      WardrikComputer.Media.detect_type("GIF89a")
      #=> {:ok, "image/gif"}
  """
  @spec detect_type(binary()) :: {:ok, String.t()} | :error
  def detect_type(<<0x89, "PNG\r\n", 0x1A, "\n", _rest::binary>>), do: {:ok, "image/png"}
  def detect_type(<<0xFF, 0xD8, 0xFF, _rest::binary>>), do: {:ok, "image/jpeg"}
  def detect_type(<<"GIF8", _rest::binary>>), do: {:ok, "image/gif"}
  def detect_type(<<"RIFF", _size::32, "WEBP", _rest::binary>>), do: {:ok, "image/webp"}
  def detect_type(<<_size::32, "ftyp", _rest::binary>>), do: {:ok, "video/mp4"}
  def detect_type(<<0x1A, 0x45, 0xDF, 0xA3, _rest::binary>>), do: {:ok, "video/webm"}
  def detect_type(_start), do: :error
end
