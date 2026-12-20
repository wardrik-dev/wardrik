defmodule WardrikA2UI.Conversion do
  @moduledoc """
  Converts resolved values the way A2UI's spec says renderers must.

    * `to_text/1` - for text: `nil` becomes `""`, maps and lists become JSON.
    * `to_boolean/1` - for `DynamicBoolean`: a validation result gives its `valid`, `"true"` and
      `"false"` count in any case, `0` is false, and other strings, maps and lists are false.
    * `to_number/1` - for `DynamicNumber`: numbers stay, numeric strings are read, anything else is
      `nil`.
  """

  @doc """
  Returns `value` as text.

      iex> WardrikA2UI.Conversion.to_text(nil)
      ""

      iex> WardrikA2UI.Conversion.to_text(%{"a" => 1})
      ~s({"a":1})
  """
  @spec to_text(term()) :: String.t()
  def to_text(nil), do: ""
  def to_text(text) when is_binary(text), do: text
  def to_text(value) when is_map(value) or is_list(value), do: JSON.encode!(value)
  def to_text(value), do: to_string(value)

  @doc """
  Returns `value` as a boolean.

      iex> WardrikA2UI.Conversion.to_boolean(%{"valid" => false})
      false

      iex> WardrikA2UI.Conversion.to_boolean("TRUE")
      true
  """
  @spec to_boolean(term()) :: boolean()
  def to_boolean(boolean) when is_boolean(boolean), do: boolean
  def to_boolean(%{"valid" => valid}) when is_boolean(valid), do: valid
  def to_boolean(text) when is_binary(text), do: String.downcase(text) == "true"
  def to_boolean(number) when is_number(number), do: number != 0
  def to_boolean(_value), do: false

  @doc """
  Returns `value` as a number, or `nil` when it isn't one.

      iex> WardrikA2UI.Conversion.to_number("2.5")
      2.5
  """
  @spec to_number(term()) :: number() | nil
  def to_number(number) when is_number(number), do: number

  def to_number(text) when is_binary(text) do
    text
    |> String.trim()
    |> Float.parse()
    |> read_parsed()
  end

  def to_number(_value), do: nil

  defp read_parsed({number, ""}) when trunc(number) == number, do: trunc(number)
  defp read_parsed({number, ""}), do: number
  defp read_parsed(_partial), do: nil
end
