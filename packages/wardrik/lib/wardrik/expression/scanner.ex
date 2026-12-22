defmodule Wardrik.Expression.Scanner do
  @moduledoc false

  @type token() ::
          {:number, number()}
          | {:string, String.t()}
          | {:name, String.t()}
          | {:symbol, String.t()}

  @symbols ["==", "!=", "<=", ">=", "&&", "||", "<", ">", "!", "(", ")", "[", "]", ".", ",", "*"]

  @doc "Splits `text` into tokens, or returns what can't be read."
  @spec scan(String.t()) :: {:ok, [token()]} | {:error, String.t()}
  def scan(text), do: scan(text, [])

  defp scan(<<>>, tokens), do: {:ok, Enum.reverse(tokens)}

  defp scan(<<space, rest::binary>>, tokens) when space in ~c" \t\r\n", do: scan(rest, tokens)

  defp scan(<<?', rest::binary>>, tokens) do
    case read_string(rest, "") do
      {:ok, string, rest} -> scan(rest, [{:string, string} | tokens])
      :error -> {:error, "a string has no closing '"}
    end
  end

  defp scan(<<char, _rest::binary>> = text, tokens) when char in ?0..?9,
    do: scan_number(text, tokens)

  defp scan(<<?-, char, _rest::binary>> = text, tokens) when char in ?0..?9,
    do: scan_number(text, tokens)

  defp scan(<<?_, _rest::binary>> = text, tokens), do: scan_name(text, tokens)

  defp scan(<<char, _rest::binary>> = text, tokens) when char in ?a..?z or char in ?A..?Z,
    do: scan_name(text, tokens)

  defp scan(text, tokens) do
    case Enum.find(@symbols, &String.starts_with?(text, &1)) do
      nil -> {:error, "#{String.first(text)} isn't part of an expression"}
      symbol -> scan_symbol(text, symbol, tokens)
    end
  end

  defp scan_name(text, tokens) do
    [name] = Regex.run(~r/\A[A-Za-z_][A-Za-z0-9_-]*/, text)
    rest = binary_part(text, byte_size(name), byte_size(text) - byte_size(name))
    scan(rest, [{:name, name} | tokens])
  end

  defp scan_symbol(text, symbol, tokens) do
    rest = String.replace_prefix(text, symbol, "")
    scan(rest, [{:symbol, symbol} | tokens])
  end

  defp read_string(<<?', ?', rest::binary>>, string), do: read_string(rest, string <> "'")
  defp read_string(<<?', rest::binary>>, string), do: {:ok, string, rest}

  defp read_string(<<char::utf8, rest::binary>>, string),
    do: read_string(rest, <<string::binary, char::utf8>>)

  defp read_string(_text, _string), do: :error

  defp scan_number(text, tokens) do
    [literal | _groups] =
      Regex.run(~r/\A-?(0x[0-9a-fA-F]+|[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?)/, text)

    case read_number(literal) do
      :error ->
        {:error, "#{String.slice(text, 0, 10)} isn't a number"}

      number ->
        rest = binary_part(text, byte_size(literal), byte_size(text) - byte_size(literal))
        scan(rest, [{:number, number} | tokens])
    end
  end

  @doc "Reads a number as an expression writes it, or returns `:error`."
  @spec read_number(String.t()) :: number() | :error
  def read_number("-" <> literal) do
    case read_number(literal) do
      :error -> :error
      number -> -number
    end
  end

  def read_number("0x" <> hex) do
    case Integer.parse(hex, 16) do
      {number, ""} -> number
      _other -> :error
    end
  end

  def read_number(literal) do
    case Integer.parse(literal) do
      {number, ""} -> number
      _other -> read_float(literal)
    end
  end

  defp read_float(literal) do
    case Float.parse(literal) do
      {number, ""} -> number
      _other -> :error
    end
  end
end
