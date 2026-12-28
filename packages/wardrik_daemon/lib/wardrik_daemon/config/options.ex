defmodule WardrikDaemon.Config.Options do
  @moduledoc false

  @doc "Loads `modules`, so the options they name exist as atoms. `Req.Steps` names `Req`'s."
  @spec load_modules([module()]) :: :ok
  def load_modules(modules), do: Enum.each(modules, &Code.ensure_loaded!/1)

  @doc """
  Returns `yaml` as `schema`'s options. `path` names the section, or is `nil` for the top level.
  """
  @spec convert(term(), keyword(), String.t() | nil) :: {:ok, keyword()} | {:error, String.t()}
  def convert(yaml, schema, path) when is_map(yaml) do
    collect(yaml, fn {key, value} ->
      with {:ok, option} <- option(key, schema, path),
           {:ok, value} <- value(schema[option], value, join(path, key)),
           do: {:ok, {option, value}}
    end)
  end

  def convert(_yaml, _schema, path), do: {:error, at(path, "is a map of options")}

  @doc "Converts `yaml` and checks it against `schema`. Returns the checked options, with their defaults."
  @spec validate(term(), keyword(), String.t() | nil) :: {:ok, keyword()} | {:error, String.t()}
  def validate(yaml, schema, path) do
    with {:ok, opts} <- convert(yaml, schema, path), do: validate_schema(opts, schema, path)
  end

  @doc "Checks `opts` against `schema`, naming `path` in the error."
  @spec validate_schema(keyword(), keyword() | NimbleOptions.t(), String.t() | nil) ::
          {:ok, keyword()} | {:error, String.t()}
  def validate_schema(opts, schema, path) do
    case NimbleOptions.validate(opts, schema) do
      {:ok, opts} -> {:ok, opts}
      {:error, error} -> {:error, message(error, path)}
    end
  end

  @doc "Calls `build`, a library's constructor. Returns its error, naming `path`, if it raises one."
  @spec call_builder((-> result), String.t()) :: {:ok, result} | {:error, String.t()}
        when result: term()
  def call_builder(build, path) do
    {:ok, build.()}
  rescue
    error in NimbleOptions.ValidationError -> {:error, message(error, path)}
    error in ArgumentError -> {:error, at(path, Exception.message(error))}
  end

  @doc "Calls `read` with each name and value in `entries`. Returns each name with its result, or the first error."
  @spec each(map() | [{term(), term()}], (term(), term() -> {:ok, result} | {:error, String.t()})) ::
          {:ok, [{term(), result}]} | {:error, String.t()}
        when result: term()
  def each(entries, read) do
    collect(entries, fn {name, value} ->
      with {:ok, result} <- read.(name, value), do: {:ok, {name, result}}
    end)
  end

  defp collect(enumerable, read) do
    result =
      Enum.reduce_while(enumerable, {:ok, []}, fn entry, {:ok, done} ->
        case read.(entry) do
          {:ok, item} -> {:cont, {:ok, [item | done]}}
          error -> {:halt, error}
        end
      end)

    with {:ok, done} <- result, do: {:ok, Enum.reverse(done)}
  end

  @doc "Returns `schema`'s options without those `doc: false` hides or `managed` names."
  @spec public(keyword() | NimbleOptions.t(), [atom()]) :: keyword()
  def public(%NimbleOptions{schema: schema}, managed), do: public(schema, managed)

  def public(schema, managed),
    do: Enum.reject(schema, fn {key, spec} -> key in managed or spec[:doc] == false end)

  @doc "Returns `message` with `path` before it."
  @spec at(String.t() | nil, String.t()) :: String.t()
  def at(nil, message), do: message
  def at(path, message), do: "#{path}: #{message}"

  defp join(nil, key), do: key
  defp join(path, key), do: "#{path}.#{key}"

  defp message(%NimbleOptions.ValidationError{message: message, keys_path: keys_path}, path),
    do: at(Enum.reduce(keys_path, path, &join(&2, &1)), message)

  @doc "Returns the atom named `text`, or `text` if there's none. For a value an option takes as an atom."
  @spec atom(term()) :: atom() | term()
  def atom(text) when is_binary(text) do
    String.to_existing_atom(text)
  rescue
    ArgumentError -> text
  end

  def atom(other), do: other

  # A schema's own options are found by name, so whether an atom happens to exist never decides
  # it. Options with no names of their own, such as `[]` or `*:`, are any atom that exists.
  defp option(key, schema, path) do
    found =
      if schema == [] or Keyword.has_key?(schema, :*) do
        atom(key)
      else
        schema
        |> Keyword.keys()
        |> Enum.find(&(Atom.to_string(&1) == to_string(key)))
      end

    if is_atom(found) and found != nil, do: {:ok, found}, else: reject_unknown(key, schema, path)
  end

  defp reject_unknown(key, [], path),
    do: {:error, at(join(path, to_string(key)), "isn't an option")}

  defp reject_unknown(key, schema, path),
    do:
      {:error,
       at(path, "unknown options [:#{key}], valid options are: #{inspect(Keyword.keys(schema))}")}

  defp value(nil, value, _path), do: {:ok, value}

  defp value(spec, map, path) when is_map(map) do
    cond do
      Keyword.has_key?(spec, :keys) -> convert(map, spec[:keys], path)
      keyword?(spec[:type]) -> convert(map, [], path)
      true -> {:ok, map}
    end
  end

  defp value(spec, text, _path) when is_binary(text), do: {:ok, choose(spec[:type], text)}
  defp value(spec, list, _path) when is_list(list), do: {:ok, list(spec[:type], list)}
  defp value(spec, number, _path) when is_integer(number), do: {:ok, widen(spec[:type], number)}
  defp value(_spec, value, _path), do: {:ok, value}

  defp widen(:float, number), do: number / 1
  defp widen(_type, number), do: number

  defp keyword?(type) when type in [:keyword_list, :non_empty_keyword_list], do: true
  defp keyword?({:or, types}), do: Enum.any?(types, &keyword?/1)
  defp keyword?(_type), do: false

  defp list({:list, type}, list),
    do: Enum.map(list, fn item -> if is_binary(item), do: choose(type, item), else: item end)

  defp list(_type, list), do: list

  defp choose({:in, choices}, text),
    do: Enum.find(choices, text, &(is_atom(&1) and Atom.to_string(&1) == text))

  defp choose({:or, types}, text), do: Enum.reduce(types, text, &choose/2)
  defp choose(_type, text), do: text
end
