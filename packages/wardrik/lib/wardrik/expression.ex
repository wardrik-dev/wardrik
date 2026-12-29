defmodule Wardrik.Expression do
  @moduledoc """
  An expression, such as `event.action == 'created' && event.issue.level > 2`.

  Workflows use expressions to pass values between steps and to decide what runs next: see [Run
  workflows](workflows.md). A webhook trigger's `when` is an expression too: see
  [Triggers](triggers.md).

      {:ok, expression} = Wardrik.Expression.parse("event.action == 'created'", ["event"])
      {:ok, true} = Wardrik.Expression.evaluate(expression, %{"event" => %{"action" => "Created"}})

  An expression may be wrapped in `${{ }}`, such as `${{ event.action == 'created' }}`. The wrapper
  changes nothing.

  ## What an expression can hold

    * Literals: `'text'` (write `''` for a quote inside it), numbers such as `42`, `-1.5`, `1e3`
      and `0xff`, `true`, `false` and `null`.
    * Contexts: the names given to `parse/2`, such as `event`. A context name that isn't given is
      refused when the expression is parsed.
    * Properties: `event.issue.title`, `event['issue']`, `event.labels[0]`. A property that doesn't
      exist is `null`. Names are matched without case when no property has the exact name.
    * Filters: `event.labels.*.name` is the list of every label's name.
    * Operators, from the one applied first: `( )`, `[ ]` and `.`, then `!`, then `<`, `<=`, `>`,
      `>=`, then `==`, `!=`, then `&&`, then `||`.
    * Functions: `contains(search, item)`, `startsWith(text, start)`, `endsWith(text, ending)`,
      `format('{0} and {1}', a, b)`, `join(list, separator)`, `toJSON(value)` and
      `fromJSON(text)`. Function names are read without case.
    * Status functions, where a workflow gives the context `job`: `success()`, `failure()` and
      `cancelled()` are `true` when `job.status` is `'success'`, `'failure'` or `'cancelled'`.
      `always()` is always `true`.

  ## How values compare

    * `==` compares text without case: `'Created' == 'created'` is `true`.
    * Values of different types are compared as numbers: `null` and `false` are `0`, `true` is
      `1`, and text is read as a number. `'1' == 1` is `true`. Text that isn't a number is equal
      to nothing, itself included when compared with a number.
    * A list or a map is never equal to anything.
    * `&&` and `||` return one of their operands, not `true` or `false`: `null || 'none'` is
      `'none'`.
    * `false`, `0`, `''` and `null` count as false. Every other value counts as true, an empty
      list or map included.
  """

  alias Wardrik.Expression.Functions
  alias Wardrik.Expression.Parser
  alias Wardrik.Expression.Value

  @enforce_keys [:text, :tree]
  defstruct [:text, :tree]

  @type t() :: %__MODULE__{text: String.t(), tree: Parser.tree()}

  @typedoc "The values an expression's contexts hold, by name in lowercase."
  @type contexts() :: %{String.t() => term()}

  @doc """
  Reads `text` as an expression that may name `contexts`.

      {:ok, expression} = Wardrik.Expression.parse("${{ event.action == 'opened' }}", ["event"])

  Returns `{:error, message}`, where the message says what doesn't read.
  """
  @spec parse(String.t(), [String.t()]) :: {:ok, t()} | {:error, String.t()}
  def parse(text, contexts) when is_binary(text) do
    source = unwrap(text)

    case Parser.parse(source, contexts) do
      {:ok, tree} -> {:ok, %__MODULE__{text: source, tree: tree}}
      {:error, why} -> {:error, why}
    end
  end

  @doc """
  Returns the value of `expression` with `contexts`.

      Wardrik.Expression.evaluate(expression, %{"event" => %{"action" => "opened"}})
      #=> {:ok, true}

  Returns `{:error, message}` when a function can't run, such as `fromJSON` given text that isn't
  JSON.
  """
  @spec evaluate(t(), contexts()) :: {:ok, term()} | {:error, String.t()}
  def evaluate(%__MODULE__{tree: tree}, contexts), do: run(tree, contexts)

  @doc """
  Returns `true` if `expression`'s value counts as true with `contexts`. An expression whose
  function can't run counts as false.
  """
  @spec true?(t(), contexts()) :: boolean()
  def true?(%__MODULE__{} = expression, contexts) do
    case evaluate(expression, contexts) do
      {:ok, value} -> Value.truthy?(value)
      {:error, _why} -> false
    end
  end

  @doc "Returns the text that `${{ }}` puts in a string for the value: `null` is `''`, a list is JSON."
  @spec to_text(term()) :: String.t()
  defdelegate to_text(value), to: Value

  defp unwrap(text) do
    trimmed = String.trim(text)

    if String.starts_with?(trimmed, "${{") and String.ends_with?(trimmed, "}}"),
      do: unwrap_braces(trimmed),
      else: trimmed
  end

  defp unwrap_braces(text) do
    text
    |> String.slice(3..-3//1)
    |> String.trim()
  end

  @doc """
  Returns `true` if `expression` calls a status function, such as `always()`. A workflow's `if`
  that calls none runs only after success, as if it were `success() && (...)`.
  """
  @spec checks_status?(t()) :: boolean()
  def checks_status?(%__MODULE__{tree: tree}), do: find_status(tree)

  @doc """
  Returns the names that `expression` reads from the context `context`. For example,
  `secrets.TOKEN` or `secrets['TOKEN']` reads `TOKEN`. A name that's computed, such as
  `secrets[inputs.name]`, isn't among them.
  """
  @spec properties(t(), String.t()) :: [String.t()]
  def properties(%__MODULE__{tree: tree}, context) do
    tree
    |> find_properties(context)
    |> Enum.uniq()
  end

  defp find_properties({:get, {:context, context}, {:literal, name}}, context)
       when is_binary(name),
       do: [name]

  defp find_properties(tree, context) when is_tuple(tree) do
    tree
    |> Tuple.to_list()
    |> Enum.flat_map(&find_properties(&1, context))
  end

  defp find_properties(trees, context) when is_list(trees),
    do: Enum.flat_map(trees, &find_properties(&1, context))

  defp find_properties(_leaf, _context), do: []

  defp find_status({:status, _function}), do: true
  defp find_status({:call, _function, args}), do: Enum.any?(args, &find_status/1)
  defp find_status({:not, tree}), do: find_status(tree)
  defp find_status({:filter, tree}), do: find_status(tree)
  defp find_status({:get, subject, key}), do: find_status(subject) or find_status(key)

  defp find_status({:compare, _operator, left, right}),
    do: find_status(left) or find_status(right)

  defp find_status({operator, left, right}) when operator in [:and, :or],
    do: find_status(left) or find_status(right)

  defp find_status(_leaf), do: false

  defp run({:literal, value}, _contexts), do: {:ok, value}
  defp run({:context, name}, contexts), do: {:ok, Map.get(contexts, name)}

  defp run({:get, _subject, _key} = tree, contexts) do
    with {:ok, value} <- follow(tree, contexts), do: {:ok, flatten(value)}
  end

  defp run({:filter, _subject} = tree, contexts) do
    with {:ok, value} <- follow(tree, contexts), do: {:ok, flatten(value)}
  end

  defp run({:not, tree}, contexts) do
    with {:ok, value} <- run(tree, contexts), do: {:ok, not Value.truthy?(value)}
  end

  defp run({:and, left, right}, contexts) do
    with {:ok, value} <- run(left, contexts), do: run_and(value, right, contexts)
  end

  defp run({:or, left, right}, contexts) do
    with {:ok, value} <- run(left, contexts), do: run_or(value, right, contexts)
  end

  defp run({:compare, operator, left, right}, contexts) do
    with {:ok, left_value} <- run(left, contexts),
         {:ok, right_value} <- run(right, contexts),
         do: {:ok, compare(operator, left_value, right_value)}
  end

  defp run({:status, "always"}, _contexts), do: {:ok, true}

  defp run({:status, status}, contexts) do
    with {:ok, current} <- run({:get, {:context, "job"}, {:literal, "status"}}, contexts),
         do: {:ok, current == status}
  end

  defp run({:call, function, args}, contexts) do
    with {:ok, values} <- run_all(args, contexts), do: Functions.call(function, values)
  end

  defp run_and(value, right, contexts) do
    if Value.truthy?(value), do: run(right, contexts), else: {:ok, value}
  end

  defp run_or(value, right, contexts) do
    if Value.truthy?(value), do: {:ok, value}, else: run(right, contexts)
  end

  defp run_all(trees, contexts) do
    trees
    |> Enum.reduce_while({:ok, []}, fn tree, {:ok, values} ->
      case run(tree, contexts) do
        {:ok, value} -> {:cont, {:ok, [value | values]}}
        error -> {:halt, error}
      end
    end)
    |> reverse_values()
  end

  defp reverse_values({:ok, values}), do: {:ok, Enum.reverse(values)}
  defp reverse_values(error), do: error

  defp compare("==", left, right), do: Value.equal?(left, right)
  defp compare("!=", left, right), do: not Value.equal?(left, right)
  defp compare(operator, left, right), do: Value.compare(operator, left, right)

  defp follow({:get, subject, key}, contexts) do
    with {:ok, value} <- follow(subject, contexts),
         {:ok, name} <- run(key, contexts),
         do: {:ok, read_property(value, name)}
  end

  defp follow({:filter, subject}, contexts) do
    with {:ok, value} <- follow(subject, contexts), do: {:ok, {:filtered, list_items(value)}}
  end

  defp follow(tree, contexts), do: run(tree, contexts)

  defp read_property({:filtered, items}, name) do
    values =
      items
      |> Enum.map(&read_property(&1, name))
      |> Enum.reject(&is_nil/1)

    {:filtered, values}
  end

  defp read_property(%{} = map, name) do
    key = Value.to_text(name)

    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> read_any_case(map, key)
    end
  end

  defp read_property(list, index) when is_list(list) and is_integer(index) and index >= 0 do
    case Enum.drop(list, index) do
      [value | _rest] -> value
      [] -> nil
    end
  end

  defp read_property(_value, _name), do: nil

  defp read_any_case(map, key) do
    lowercase = String.downcase(key)

    Enum.find_value(map, fn {name, value} ->
      if is_binary(name) and String.downcase(name) == lowercase, do: value
    end)
  end

  defp list_items({:filtered, items}), do: Enum.flat_map(items, &list_items/1)
  defp list_items(%{} = map), do: Map.values(map)
  defp list_items(list) when is_list(list), do: list
  defp list_items(_value), do: []

  defp flatten({:filtered, items}), do: items
  defp flatten(value), do: value
end
