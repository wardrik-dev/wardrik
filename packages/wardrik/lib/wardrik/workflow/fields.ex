defmodule Wardrik.Workflow.Fields do
  @moduledoc false

  alias Wardrik.Expression
  alias Wardrik.Expression.Template

  @name ~r/\A[A-Za-z_][A-Za-z0-9_-]*\z/

  @doc "Refuses a key of `fields` that isn't in `keys`."
  @spec check_keys(map(), [String.t()], String.t()) :: :ok | {:error, String.t()}
  def check_keys(fields, keys, where) do
    case Map.keys(fields) -- keys do
      [] -> :ok
      [key | _rest] -> {:error, "#{where}: #{key} isn't a setting here"}
    end
  end

  @doc "Returns `name` if it starts with a letter or `_` and holds only letters, digits, `_` and `-`."
  @spec check_name(term(), String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def check_name(name, where) when is_binary(name) do
    if Regex.match?(@name, name),
      do: {:ok, name},
      else:
        {:error,
         "#{where}: #{name} must start with a letter or _ and hold only letters, digits, _ and -"}
  end

  def check_name(_name, where), do: {:error, "#{where} is a name given as text"}

  @doc "Returns the text at `key`, `default` if it's missing."
  @spec fetch_text(map(), String.t(), String.t(), String.t() | nil) ::
          {:ok, String.t() | nil} | {:error, String.t()}
  def fetch_text(fields, key, where, default \\ nil) do
    case Map.get(fields, key, default) do
      text when is_binary(text) or is_nil(text) -> {:ok, text}
      _other -> {:error, "#{where}: #{key} is text"}
    end
  end

  @doc "Returns the expression at `key`, or the one in `default` if it's missing."
  @spec fetch_expression(map(), String.t(), [String.t()], String.t(), String.t()) ::
          {:ok, Expression.t()} | {:error, String.t()}
  def fetch_expression(fields, key, contexts, where, default) do
    case Map.get(fields, key, default) do
      value when is_boolean(value) ->
        parse_expression(to_string(value), contexts, "#{where}.#{key}")

      text when is_binary(text) ->
        parse_expression(text, contexts, "#{where}.#{key}")

      _other ->
        {:error, "#{where}: #{key} is an expression given as text"}
    end
  end

  defp parse_expression(text, contexts, where) do
    case Expression.parse(text, contexts) do
      {:ok, expression} -> {:ok, expression}
      {:error, why} -> {:error, "#{where} doesn't read: #{why}"}
    end
  end

  @doc "Returns the text at `key` as a template, or `nil` if it's missing."
  @spec fetch_template(map(), String.t(), [String.t()], String.t()) ::
          {:ok, Template.t() | nil} | {:error, String.t()}
  def fetch_template(fields, key, contexts, where) do
    case Map.get(fields, key) do
      nil -> {:ok, nil}
      value -> parse_template(value, contexts, "#{where}.#{key}")
    end
  end

  @doc "Returns the map at `key`, its values read as templates."
  @spec fetch_templates(map(), String.t(), [String.t()], String.t()) ::
          {:ok, %{String.t() => Template.t()}} | {:error, String.t()}
  def fetch_templates(fields, key, contexts, where) do
    case Map.get(fields, key, %{}) do
      values when is_map(values) -> parse_templates(values, contexts, "#{where}.#{key}")
      _other -> {:error, "#{where}: #{key} is a map of names to text"}
    end
  end

  defp parse_templates(values, contexts, where) do
    Enum.reduce_while(values, {:ok, %{}}, fn {name, value}, {:ok, templates} ->
      case parse_template(value, contexts, "#{where}.#{name}") do
        {:ok, template} -> {:cont, {:ok, Map.put(templates, to_string(name), template)}}
        {:error, why} -> {:halt, {:error, why}}
      end
    end)
  end

  defp parse_template(value, contexts, where)
       when is_binary(value) or is_number(value) or is_boolean(value) do
    text = to_string(value)

    case Template.parse(text, contexts) do
      {:ok, template} -> {:ok, template}
      {:error, why} -> {:error, "#{where} doesn't read: #{why}"}
    end
  end

  defp parse_template(_value, _contexts, where), do: {:error, "#{where} is text"}

  @doc "Returns minutes at `key` as milliseconds, or `default` minutes if it's missing."
  @spec fetch_minutes(map(), String.t(), pos_integer() | nil, String.t()) ::
          {:ok, pos_integer() | nil} | {:error, String.t()}
  def fetch_minutes(fields, key, default, where) do
    case Map.get(fields, key, default) do
      nil -> {:ok, nil}
      minutes when is_number(minutes) and minutes > 0 -> {:ok, round(minutes * 60_000)}
      _other -> {:error, "#{where}: #{key} is a number of minutes above 0"}
    end
  end

  @doc "Returns the boolean at `key`, `false` if it's missing."
  @spec fetch_boolean(map(), String.t(), String.t()) :: {:ok, boolean()} | {:error, String.t()}
  def fetch_boolean(fields, key, where) do
    case Map.get(fields, key, false) do
      value when is_boolean(value) -> {:ok, value}
      _other -> {:error, "#{where}: #{key} is true or false"}
    end
  end

  @doc "Returns the names at `key`, a name or a list of names, in a list."
  @spec fetch_names(map(), String.t(), String.t()) :: {:ok, [String.t()]} | {:error, String.t()}
  def fetch_names(fields, key, where) do
    case Map.get(fields, key, []) do
      name when is_binary(name) -> {:ok, [name]}
      names when is_list(names) -> check_names(names, "#{where}.#{key}")
      _other -> {:error, "#{where}: #{key} is a name or a list of names"}
    end
  end

  defp check_names(names, where) do
    if Enum.all?(names, &is_binary/1),
      do: {:ok, names},
      else: {:error, "#{where} is a list of names"}
  end
end
