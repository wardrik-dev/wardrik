defmodule Wardrik.Expression.Value do
  @moduledoc false

  alias Wardrik.Expression.Scanner

  @doc "Returns `false` for `false`, `0`, `\"\"` and `nil`, and `true` for anything else."
  @spec truthy?(term()) :: boolean()
  def truthy?(value), do: value not in [false, nil, "", 0, +0.0, -0.0]

  @doc """
  Returns whether two values are equal. Text is compared without case. Values of different types
  are compared as numbers. Lists and maps are never equal.
  """
  @spec equal?(term(), term()) :: boolean()
  def equal?(left, right) when is_binary(left) and is_binary(right),
    do: String.downcase(left) == String.downcase(right)

  def equal?(left, right) when is_number(left) and is_number(right), do: left == right
  def equal?(left, right) when is_boolean(left) and is_boolean(right), do: left == right
  def equal?(nil, nil), do: true

  def equal?(left, right) do
    left_number = to_number(left)
    right_number = to_number(right)
    is_number(left_number) and is_number(right_number) and left_number == right_number
  end

  @doc """
  Compares two values with `<`, `<=`, `>` or `>=`. Two texts are compared without case, and any
  other values as numbers. A value that isn't a number compares as `false`.
  """
  @spec compare(String.t(), term(), term()) :: boolean()
  def compare(operator, left, right) when is_binary(left) and is_binary(right) do
    left_text = String.downcase(left)
    right_text = String.downcase(right)
    apply_comparison(operator, left_text, right_text)
  end

  def compare(operator, left, right) do
    left_number = to_number(left)
    right_number = to_number(right)

    is_number(left_number) and is_number(right_number) and
      apply_comparison(operator, left_number, right_number)
  end

  defp apply_comparison("<", left, right), do: left < right
  defp apply_comparison("<=", left, right), do: left <= right
  defp apply_comparison(">", left, right), do: left > right
  defp apply_comparison(">=", left, right), do: left >= right

  @doc """
  Returns the value as a number: `nil` and `false` are `0`, `true` is `1`, and text is read as a
  number, with `""` as `0`. Returns `:nan` for anything else.
  """
  @spec to_number(term()) :: number() | :nan
  def to_number(value) when is_number(value), do: value
  def to_number(nil), do: 0
  def to_number(false), do: 0
  def to_number(true), do: 1

  def to_number(value) when is_binary(value) do
    value
    |> String.trim()
    |> read_text_number()
  end

  def to_number(_value), do: :nan

  defp read_text_number(""), do: 0

  defp read_text_number(text) do
    case Scanner.read_number(text) do
      :error -> :nan
      number -> number
    end
  end

  @doc """
  Returns the value as text: `nil` is `""`, a whole number has no decimals, and a list or map is
  JSON.
  """
  @spec to_text(term()) :: String.t()
  def to_text(nil), do: ""
  def to_text(value) when is_binary(value), do: value
  def to_text(value) when is_boolean(value), do: Atom.to_string(value)
  def to_text(value) when is_integer(value), do: Integer.to_string(value)

  def to_text(value) when is_float(value) and value == round(value) do
    whole = trunc(value)
    Integer.to_string(whole)
  end

  def to_text(value) when is_float(value), do: Float.to_string(value)

  def to_text(value), do: JSON.encode!(value)
end
