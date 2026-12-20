defmodule WardrikA2UI.Template do
  @moduledoc """
  Parses the `${...}` expressions in a `formatString` value into the parts to join.

  A part is text, or an expression written as the A2UI value it stands for: a path becomes
  `%{"@path" => path}`, and a call becomes `%{"@call" => name, "args" => args}`.

      iex> WardrikA2UI.Template.parse("Hi ${/user/name}!")
      {:ok, ["Hi ", %{"@path" => "/user/name"}, "!"]}

      iex> WardrikA2UI.Template.parse("${formatDate(value:${/at}, format:'HH:mm')}")
      {:ok, [%{"@call" => "formatDate", "args" => %{"value" => %{"@path" => "/at"}, "format" => "HH:mm"}}]}

  `\\${` is a literal `${`. An argument is a quoted string, a number, `true`, `false`, `null`, a
  nested `${...}`, or a path.
  """

  @doc "Splits `template` into text and expressions, or says why it can't."
  @spec parse(String.t()) :: {:ok, [String.t() | map()]} | {:error, String.t()}
  def parse(template), do: read_text(template, "", [])

  defp read_text("", text, parts), do: {:ok, finish(parts, text)}
  defp read_text("\\${" <> rest, text, parts), do: read_text(rest, text <> "${", parts)

  defp read_text("${" <> rest, text, parts) do
    parts = add_text(parts, text)

    with {:ok, expression, rest} <- read_expression(rest),
         {:ok, rest} <- expect(rest, "}"),
         do: read_text(rest, "", [expression | parts])
  end

  defp read_text(<<char::utf8, rest::binary>>, text, parts),
    do: read_text(rest, <<text::binary, char::utf8>>, parts)

  defp finish(parts, text) do
    parts
    |> add_text(text)
    |> Enum.reverse()
  end

  defp add_text(parts, ""), do: parts
  defp add_text(parts, text), do: [text | parts]

  defp read_expression(source) do
    source = String.trim_leading(source)

    case Regex.run(~r/\A(@?[A-Za-z_][A-Za-z0-9_]*)\s*\(/, source) do
      [matched, name] ->
        source
        |> drop_prefix(matched)
        |> String.trim_leading()
        |> read_call(name)

      nil ->
        read_path(source, ["}"])
    end
  end

  defp read_call(source, name) do
    with {:ok, args, rest} <- read_args(source, %{}),
         do: {:ok, %{"@call" => name, "args" => args}, rest}
  end

  defp read_args(")" <> rest, args), do: {:ok, args, rest}

  defp read_args(source, args) do
    case Regex.run(~r/\A([A-Za-z_][A-Za-z0-9_]*)\s*:\s*/, source) do
      [matched, key] ->
        source
        |> drop_prefix(matched)
        |> read_argument()
        |> add_argument(key, args)

      nil ->
        {:error, "A function's arguments must be written as name:value."}
    end
  end

  defp add_argument({:ok, value, rest}, key, args) do
    args = Map.put(args, key, value)

    rest
    |> String.trim_leading()
    |> continue_args(args)
  end

  defp add_argument(error, _key, _args), do: error

  defp continue_args("," <> rest, args) do
    rest
    |> String.trim_leading()
    |> read_args(args)
  end

  defp continue_args(")" <> rest, args), do: {:ok, args, rest}
  defp continue_args(_rest, _args), do: {:error, "A function call is missing its closing )."}

  defp read_argument("${" <> rest) do
    with {:ok, expression, rest} <- read_expression(rest),
         {:ok, rest} <- expect(rest, "}"),
         do: {:ok, expression, rest}
  end

  defp read_argument("'" <> rest), do: read_quoted(rest, "'")
  defp read_argument("\"" <> rest), do: read_quoted(rest, "\"")

  defp read_argument(source) do
    case Regex.run(~r/\A(true|false|null|-?\d+(?:\.\d+)?)(?=\s*[,)])/, source) do
      [matched, literal] ->
        value = JSON.decode!(literal)
        {:ok, value, drop_prefix(source, matched)}

      nil ->
        read_path(source, [",", ")"])
    end
  end

  defp read_quoted(source, quote) do
    case String.split(source, quote, parts: 2) do
      [text, rest] -> {:ok, text, rest}
      [_unclosed] -> {:error, "A quoted argument is missing its closing #{quote}."}
    end
  end

  defp read_path(source, stops) do
    case :binary.match(source, stops) do
      {at, _length} ->
        <<path::binary-size(^at), rest::binary>> = source
        {:ok, %{"@path" => String.trim(path)}, rest}

      :nomatch ->
        {:error, "An expression is missing its closing }."}
    end
  end

  defp drop_prefix(source, prefix) do
    size = byte_size(prefix)
    <<_prefix::binary-size(^size), rest::binary>> = source
    rest
  end

  defp expect(source, token) do
    source
    |> String.trim_leading()
    |> String.split_at(byte_size(token))
    |> match_token(token)
  end

  defp match_token({token, rest}, token), do: {:ok, rest}
  defp match_token(_split, token), do: {:error, "An expression is missing its closing #{token}."}
end
