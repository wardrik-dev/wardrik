defmodule Wardrik.Expression.Parser do
  @moduledoc false

  alias Wardrik.Expression.Functions
  alias Wardrik.Expression.Scanner

  @type tree() ::
          {:literal, term()}
          | {:context, String.t()}
          | {:get, tree(), tree()}
          | {:filter, tree()}
          | {:not, tree()}
          | {:compare, String.t(), tree(), tree()}
          | {:and, tree(), tree()}
          | {:or, tree(), tree()}
          | {:call, String.t(), [tree()]}
          | {:status, String.t()}

  @literals %{"true" => true, "false" => false, "null" => nil}
  @status_functions ["success", "failure", "cancelled", "always"]

  @doc """
  Reads `text` as one expression whose names are among `contexts`. Returns the expression's tree,
  or a message that says what doesn't read.
  """
  @spec parse(String.t(), [String.t()]) :: {:ok, tree()} | {:error, String.t()}
  def parse(text, contexts) do
    names = Enum.map(contexts, &String.downcase/1)

    with {:ok, tokens} <- Scanner.scan(text),
         {:ok, tree, rest} <- parse_or(tokens, names) do
      check_end(tree, rest)
    end
  end

  defp check_end(tree, []), do: {:ok, tree}
  defp check_end(_tree, [token | _rest]), do: {:error, "#{show(token)} is out of place"}

  defp parse_or(tokens, names), do: parse_left(tokens, names, ["||"], &parse_and/2)
  defp parse_and(tokens, names), do: parse_left(tokens, names, ["&&"], &parse_equality/2)

  defp parse_equality(tokens, names),
    do: parse_left(tokens, names, ["==", "!="], &parse_comparison/2)

  defp parse_comparison(tokens, names),
    do: parse_left(tokens, names, ["<", "<=", ">", ">="], &parse_unary/2)

  defp parse_left(tokens, names, operators, parse_next) do
    with {:ok, left, rest} <- parse_next.(tokens, names),
         do: continue_left(left, rest, names, operators, parse_next)
  end

  defp continue_left(left, [{:symbol, operator} | rest] = tokens, names, operators, parse_next) do
    if operator in operators do
      with {:ok, right, rest} <- parse_next.(rest, names) do
        tree = build_operation(operator, left, right)
        continue_left(tree, rest, names, operators, parse_next)
      end
    else
      {:ok, left, tokens}
    end
  end

  defp continue_left(left, tokens, _names, _operators, _parse_next), do: {:ok, left, tokens}

  defp build_operation("||", left, right), do: {:or, left, right}
  defp build_operation("&&", left, right), do: {:and, left, right}
  defp build_operation(operator, left, right), do: {:compare, operator, left, right}

  defp parse_unary([{:symbol, "!"} | rest], names) do
    with {:ok, tree, rest} <- parse_unary(rest, names), do: {:ok, {:not, tree}, rest}
  end

  defp parse_unary(tokens, names) do
    with {:ok, tree, rest} <- parse_primary(tokens, names), do: parse_postfix(tree, rest, names)
  end

  defp parse_postfix(tree, [{:symbol, "."}, {:symbol, "*"} | rest], names),
    do: parse_postfix({:filter, tree}, rest, names)

  defp parse_postfix(tree, [{:symbol, "."}, {:name, key} | rest], names),
    do: parse_postfix({:get, tree, {:literal, key}}, rest, names)

  defp parse_postfix(_tree, [{:symbol, "."} | _rest], _names),
    do: {:error, "a . is followed by a property name"}

  defp parse_postfix(tree, [{:symbol, "["}, {:symbol, "*"}, {:symbol, "]"} | rest], names),
    do: parse_postfix({:filter, tree}, rest, names)

  defp parse_postfix(tree, [{:symbol, "["} | rest], names) do
    with {:ok, key, rest} <- parse_or(rest, names),
         {:ok, rest} <- expect(rest, "]"),
         do: parse_postfix({:get, tree, key}, rest, names)
  end

  defp parse_postfix(tree, tokens, _names), do: {:ok, tree, tokens}

  defp parse_primary([{:number, number} | rest], _names), do: {:ok, {:literal, number}, rest}
  defp parse_primary([{:string, string} | rest], _names), do: {:ok, {:literal, string}, rest}

  defp parse_primary([{:name, name}, {:symbol, "("} | rest], names) do
    with {:ok, args, rest} <- parse_args(rest, names, []),
         {:ok, tree} <- read_call(String.downcase(name), name, args, names),
         do: {:ok, tree, rest}
  end

  defp parse_primary([{:name, name} | rest], names) do
    case Map.fetch(@literals, name) do
      {:ok, value} -> {:ok, {:literal, value}, rest}
      :error -> read_context(name, rest, names)
    end
  end

  defp parse_primary([{:symbol, "("} | rest], names) do
    with {:ok, tree, rest} <- parse_or(rest, names),
         {:ok, rest} <- expect(rest, ")"),
         do: {:ok, tree, rest}
  end

  defp parse_primary([], _names), do: {:error, "the expression ends too soon"}
  defp parse_primary([token | _rest], _names), do: {:error, "#{show(token)} is out of place"}

  defp read_context(name, rest, names) do
    context = String.downcase(name)

    if context in names,
      do: {:ok, {:context, context}, rest},
      else: {:error, describe_unknown_context(name, names)}
  end

  defp read_call(function, name, [], names) when function in @status_functions,
    do: read_status(function, name, "job" in names)

  defp read_call(_function, name, args, _names) do
    with {:ok, function} <- Functions.check(name, length(args)),
         do: {:ok, {:call, function, args}}
  end

  defp read_status(function, _name, true), do: {:ok, {:status, function}}

  defp read_status(_function, name, false),
    do: {:error, "#{name}() can be used only in a workflow"}

  defp describe_unknown_context(name, names),
    do: "#{name} isn't a context. The contexts here are #{Enum.join(names, ", ")}"

  defp parse_args([{:symbol, ")"} | rest], _names, []), do: {:ok, [], rest}

  defp parse_args(tokens, names, args) do
    with {:ok, arg, rest} <- parse_or(tokens, names), do: continue_args(rest, names, [arg | args])
  end

  defp continue_args([{:symbol, ","} | rest], names, args), do: parse_args(rest, names, args)
  defp continue_args([{:symbol, ")"} | rest], _names, args), do: {:ok, Enum.reverse(args), rest}
  defp continue_args(_tokens, _names, _args), do: {:error, "a function's arguments end with )"}

  defp expect([{:symbol, symbol} | rest], symbol), do: {:ok, rest}
  defp expect(_tokens, symbol), do: {:error, "a #{symbol} is missing"}

  defp show({:symbol, symbol}), do: symbol
  defp show({:name, name}), do: name
  defp show({:string, string}), do: "'#{string}'"
  defp show({:number, number}), do: to_string(number)
end
