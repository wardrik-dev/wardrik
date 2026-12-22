defmodule Wardrik.Expression.Functions do
  @moduledoc false

  alias Wardrik.Expression.Value

  @arities %{
    "contains" => 2..2,
    "startswith" => 2..2,
    "endswith" => 2..2,
    "format" => 1..100,
    "join" => 1..2,
    "tojson" => 1..1,
    "fromjson" => 1..1
  }

  @names %{
    "contains" => "contains",
    "startswith" => "startsWith",
    "endswith" => "endsWith",
    "format" => "format",
    "join" => "join",
    "tojson" => "toJSON",
    "fromjson" => "fromJSON"
  }

  @doc """
  Returns the function's name in lowercase if an expression can call it with `count` arguments.
  Names are read without case.
  """
  @spec check(String.t(), non_neg_integer()) :: {:ok, String.t()} | {:error, String.t()}
  def check(name, count) do
    function = String.downcase(name)

    case Map.fetch(@arities, function) do
      {:ok, arities} -> check_arity(function, count, arities)
      :error -> {:error, describe_unknown_function(name)}
    end
  end

  defp check_arity(function, count, arities) do
    if count in arities,
      do: {:ok, function},
      else: {:error, "#{@names[function]} takes #{describe_arities(arities)}, not #{count}"}
  end

  defp describe_arities(first..first//1), do: "#{first} arguments"
  defp describe_arities(first..last//1), do: "#{first} to #{last} arguments"

  defp describe_unknown_function(name) do
    known =
      @names
      |> Map.values()
      |> Enum.sort()
      |> Enum.join(", ")

    "#{name} isn't a function. The functions are #{known}"
  end

  @doc "Calls the function with the values of its arguments."
  @spec call(String.t(), [term()]) :: {:ok, term()} | {:error, String.t()}
  def call("contains", [search, item]) when is_list(search),
    do: {:ok, Enum.any?(search, &Value.equal?(&1, item))}

  def call("contains", [search, item]), do: {:ok, compare_text(search, item, &String.contains?/2)}

  def call("startswith", [text, start]),
    do: {:ok, compare_text(text, start, &String.starts_with?/2)}

  def call("endswith", [text, ending]),
    do: {:ok, compare_text(text, ending, &String.ends_with?/2)}

  def call("join", [values]), do: call("join", [values, ","])

  def call("join", [values, separator]) when is_list(values) do
    text = Value.to_text(separator)
    {:ok, Enum.map_join(values, text, &Value.to_text/1)}
  end

  def call("join", [value, _separator]), do: {:ok, Value.to_text(value)}
  def call("tojson", [value]), do: {:ok, JSON.encode!(value)}
  def call("fromjson", [text]), do: decode_json(text)
  def call("format", [template | values]), do: format(template, values)

  defp compare_text(text, part, compare) do
    text =
      text
      |> Value.to_text()
      |> String.downcase()

    part =
      part
      |> Value.to_text()
      |> String.downcase()

    compare.(text, part)
  end

  defp decode_json(text) do
    json = Value.to_text(text)

    case JSON.decode(json) do
      {:ok, value} -> {:ok, value}
      {:error, _reason} -> {:error, "fromJSON was given text that isn't JSON"}
    end
  end

  defp format(template, values) do
    template
    |> Value.to_text()
    |> fill(values, "")
  end

  defp fill(<<"{{", rest::binary>>, values, text), do: fill(rest, values, text <> "{")
  defp fill(<<"}}", rest::binary>>, values, text), do: fill(rest, values, text <> "}")

  defp fill(<<"{", rest::binary>> = template, values, text) do
    case Integer.parse(rest) do
      {index, "}" <> rest} -> fill_value(index, rest, values, text)
      _other -> {:error, "format has a { that isn't {N} or {{ in #{inspect(template)}"}
    end
  end

  defp fill(<<char::utf8, rest::binary>>, values, text),
    do: fill(rest, values, <<text::binary, char::utf8>>)

  defp fill(<<>>, _values, text), do: {:ok, text}

  defp fill_value(index, rest, values, text) when index >= 0 and index < length(values) do
    value =
      values
      |> Enum.at(index)
      |> Value.to_text()

    fill(rest, values, text <> value)
  end

  defp fill_value(index, _rest, values, _text),
    do: {:error, "format has {#{index}}, but was given #{length(values)} values"}
end
