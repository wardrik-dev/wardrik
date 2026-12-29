defmodule Wardrik.Workflow.Strategy do
  @moduledoc """
  Runs a job once for each combination of a matrix, written as `strategy:`.

  It's the `strategy` key of a `Wardrik.Workflow.Job`. [Run workflows](workflows.md) introduces
  jobs.

      test:
        runs-on: local
        strategy:
          matrix:
            elixir: ["1.18", "1.19"]
            db: [postgres, sqlite]
            exclude:
              - elixir: "1.18"
                db: sqlite
          max-parallel: 2
        steps:
          - run: mix test
            env:
              ELIXIR: ${{ matrix.elixir }}

    * `matrix` - a map of names to lists of values. The job runs once for each combination, and
      reads the combination's values in `matrix`.
      * `exclude` - combinations to leave out. A combination is left out when it has every value
        an entry names.
      * `include` - more combinations. An entry whose values match combinations, on the names
        the lists give, adds its other values to them, without changing theirs. An entry that
        matches none is a combination of its own.
    * `matrix` may instead be an expression that gives such a map, such as
      `${{ fromJSON(needs.plan.outputs.tasks) }}`. It's read when the job starts.
    * `fail-fast` - when a combination fails, the ones still waiting or running are cancelled.
      `true` unless set.
    * `max-parallel` - the most combinations that run at once. All of them unless set.

  A matrix has at most 256 combinations. Each combination runs on a machine of its own. The
  job's outputs are each combination's outputs, merged in order, and the job fails when a
  combination fails without `continue-on-error`.
  """

  alias Wardrik.Expression
  alias Wardrik.Workflow.Fields

  @enforce_keys [:matrix, :fail_fast, :max_parallel]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{
          matrix: [map()] | Expression.t(),
          fail_fast: boolean(),
          max_parallel: pos_integer() | nil
        }

  @keys ["matrix", "fail-fast", "max-parallel"]
  @most 256

  @doc """
  Reads a job's `strategy`.

  ## Options

    * `:contexts` - the contexts a matrix written as an expression may name.
    * `:at` - where it is, for messages, such as `jobs.test.strategy`.
  """
  @spec decode(term(), contexts: [String.t()], at: String.t()) ::
          {:ok, t()} | {:error, String.t()}
  def decode(fields, opts) when is_map(fields) do
    where = Keyword.fetch!(opts, :at)

    with :ok <- Fields.check_keys(fields, @keys, where),
         {:ok, matrix} <- fetch_matrix(fields, opts[:contexts], where),
         {:ok, fail_fast} <- fetch_fail_fast(fields, where),
         {:ok, most} <- fetch_max_parallel(fields, where) do
      {:ok, %__MODULE__{matrix: matrix, fail_fast: fail_fast, max_parallel: most}}
    end
  end

  def decode(_fields, opts), do: {:error, "#{opts[:at]} is a map with matrix"}

  @doc """
  Returns the combinations of the strategy's matrix, reading one written as an expression with
  `contexts`.
  """
  @spec combine(t(), map()) :: {:ok, [map()]} | {:error, String.t()}
  def combine(%__MODULE__{matrix: %Expression{} = expression}, contexts) do
    case Expression.evaluate(expression, contexts) do
      {:ok, matrix} -> expand(matrix, "The matrix")
      {:error, why} -> {:error, "The matrix couldn't be read: #{why}"}
    end
  end

  def combine(%__MODULE__{matrix: combinations}, _contexts), do: {:ok, combinations}

  defp fetch_matrix(%{"matrix" => matrix} = fields, contexts, where) when is_binary(matrix),
    do: Fields.fetch_expression(fields, "matrix", contexts, where, matrix)

  defp fetch_matrix(%{"matrix" => matrix}, _contexts, where),
    do: expand(matrix, "#{where}.matrix")

  defp fetch_matrix(_fields, _contexts, where), do: {:error, "#{where} needs a matrix"}

  defp expand(matrix, where) when is_map(matrix) do
    {lists, extra} = Map.split(matrix, Map.keys(matrix) -- ["include", "exclude"])

    with :ok <- check_lists(lists, where),
         {:ok, exclude} <- fetch_entries(extra, "exclude", where),
         {:ok, include} <- fetch_entries(extra, "include", where) do
      lists
      |> product()
      |> Enum.reject(fn combination -> Enum.any?(exclude, &matches?(combination, &1)) end)
      |> add_included(include, Map.keys(lists))
      |> check_size(where)
    end
  end

  defp expand(_matrix, where),
    do: {:error, "#{where} is a map of names to lists, with include and exclude"}

  defp check_lists(lists, where) do
    Enum.find_value(lists, :ok, fn
      {_name, [_first | _rest]} -> nil
      {name, _value} -> {:error, "#{where}.#{name} is a list with at least one value"}
    end)
  end

  defp fetch_entries(extra, key, where) do
    case Map.get(extra, key, []) do
      entries when is_list(entries) -> check_entries(entries, "#{where}.#{key}")
      _other -> {:error, "#{where}.#{key} is a list of maps"}
    end
  end

  defp check_entries(entries, where) do
    if Enum.all?(entries, &(is_map(&1) and map_size(&1) > 0)),
      do: {:ok, entries},
      else: {:error, "#{where} is a list of maps"}
  end

  defp product(lists) when map_size(lists) == 0, do: []

  defp product(lists) do
    Enum.reduce(lists, [%{}], fn {name, values}, combinations ->
      for combination <- combinations, value <- values, do: Map.put(combination, name, value)
    end)
  end

  defp add_included(combinations, include, names) do
    Enum.reduce(include, combinations, &include(&2, &1, names))
  end

  defp include(combinations, entry, names) do
    {named, others} = Map.split(entry, names)
    matching = Enum.filter(combinations, &matches?(&1, named))

    if matching == [],
      do: combinations ++ [entry],
      else: Enum.map(combinations, &extend(&1, named, others))
  end

  defp extend(combination, named, others) do
    if matches?(combination, named),
      do: Map.merge(others, combination),
      else: combination
  end

  defp matches?(combination, entry),
    do: Enum.all?(entry, fn {name, value} -> Map.get(combination, name) == value end)

  defp check_size(combinations, where) do
    case length(combinations) do
      0 ->
        {:error, "#{where} has no combinations"}

      count when count > @most ->
        {:error, "#{where} has #{count} combinations, more than #{@most}"}

      _count ->
        {:ok, combinations}
    end
  end

  defp fetch_fail_fast(fields, where) do
    case Map.get(fields, "fail-fast", true) do
      value when is_boolean(value) -> {:ok, value}
      _other -> {:error, "#{where}: fail-fast is true or false"}
    end
  end

  defp fetch_max_parallel(fields, where) do
    case Map.get(fields, "max-parallel") do
      nil -> {:ok, nil}
      most when is_integer(most) and most > 0 -> {:ok, most}
      _other -> {:error, "#{where}: max-parallel is a whole number above 0"}
    end
  end
end
