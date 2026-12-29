defmodule Wardrik.Workflow.Input do
  @moduledoc """
  An input that a workflow run is started with, declared in `on.workflow_dispatch.inputs`.

  `Wardrik.Workflows.run/2` starts a run with values for the inputs, and the workflow's
  expressions read them as `inputs`. [Run workflows](workflows.md) shows both.

      inputs:
        issue:
          description: The issue to fix
          required: true
        level:
          type: choice
          options: [low, high]
          default: low

    * `type` - `string` (default), `boolean`, `number` or `choice`.
    * `options` - the values a `choice` may take.
    * `required` - a run can't start without it, unless it has a `default`.
    * `default` - the value when a run doesn't give one.
  """

  alias Wardrik.Workflow.Fields

  @enforce_keys [:name, :type]
  defstruct [:name, :type, :description, :default, required: false, options: []]

  @type t() :: %__MODULE__{
          name: String.t(),
          type: String.t(),
          description: String.t() | nil,
          default: term(),
          required: boolean(),
          options: [String.t()]
        }

  @keys ["description", "type", "required", "default", "options"]
  @types ["string", "boolean", "number", "choice"]

  @doc "Reads the input `name` from its fields."
  @spec decode(String.t(), term()) :: {:ok, t()} | {:error, String.t()}
  def decode(name, fields) when is_map(fields) do
    where = "inputs.#{name}"

    with {:ok, name} <- Fields.check_name(name, where),
         :ok <- Fields.check_keys(fields, @keys, where),
         {:ok, description} <- Fields.fetch_text(fields, "description", where),
         {:ok, type} <- fetch_type(fields, where),
         {:ok, required} <- Fields.fetch_boolean(fields, "required", where),
         {:ok, options} <- fetch_options(fields, type, where) do
      input = %__MODULE__{
        name: name,
        type: type,
        description: description,
        required: required,
        options: options
      }

      put_default(input, Map.fetch(fields, "default"), where)
    end
  end

  def decode(name, nil), do: decode(name, %{})
  def decode(name, _fields), do: {:error, "inputs.#{name} is a map"}

  @doc "Returns the value given for the input, or its default. Reads text as the input's type."
  @spec read(t(), {:ok, term()} | :error) :: {:ok, term()} | {:error, String.t()}
  def read(%__MODULE__{default: default}, :error) when not is_nil(default),
    do: {:ok, default}

  def read(%__MODULE__{required: true, name: name}, :error),
    do: {:error, "the input #{name} is required"}

  def read(%__MODULE__{}, :error), do: {:ok, nil}
  def read(%__MODULE__{} = input, {:ok, value}), do: cast(input, value)

  defp fetch_type(fields, where) do
    case Map.get(fields, "type", "string") do
      type when type in @types -> {:ok, type}
      _other -> {:error, "#{where}: type is one of #{Enum.join(@types, ", ")}"}
    end
  end

  defp fetch_options(%{"options" => [_first | _rest] = options}, "choice", where) do
    if Enum.all?(options, &is_binary/1),
      do: {:ok, options},
      else: {:error, "#{where}: options is a list of text"}
  end

  defp fetch_options(_fields, "choice", where),
    do: {:error, "#{where} is a choice, so it needs options"}

  defp fetch_options(%{"options" => _options}, _type, where),
    do: {:error, "#{where}: only a choice has options"}

  defp fetch_options(_fields, _type, _where), do: {:ok, []}

  defp put_default(input, :error, _where), do: {:ok, input}

  defp put_default(input, {:ok, value}, where) do
    case cast(input, value) do
      {:ok, default} -> {:ok, %{input | default: default}}
      {:error, why} -> {:error, "#{where}: the default doesn't fit: #{why}"}
    end
  end

  defp cast(%__MODULE__{type: "string"} = input, value), do: cast_string(input, value)
  defp cast(%__MODULE__{type: "boolean"} = input, value), do: cast_boolean(input, value)
  defp cast(%__MODULE__{type: "number"} = input, value), do: cast_number(input, value)
  defp cast(%__MODULE__{type: "choice"} = input, value), do: cast_choice(input, value)

  defp cast_string(_input, value) when is_binary(value), do: {:ok, value}
  defp cast_string(_input, value) when is_number(value), do: {:ok, to_string(value)}
  defp cast_string(input, _value), do: refuse(input)

  defp cast_boolean(_input, value) when is_boolean(value), do: {:ok, value}
  defp cast_boolean(_input, "true"), do: {:ok, true}
  defp cast_boolean(_input, "false"), do: {:ok, false}
  defp cast_boolean(input, _value), do: refuse(input)

  defp cast_number(_input, value) when is_number(value), do: {:ok, value}
  defp cast_number(input, value) when is_binary(value), do: read_number(input, value)
  defp cast_number(input, _value), do: refuse(input)

  defp cast_choice(%__MODULE__{options: options} = input, value) do
    if value in options,
      do: {:ok, value},
      else: {:error, "#{input.name} is one of #{Enum.join(options, ", ")}"}
  end

  defp refuse(%__MODULE__{name: name, type: type}), do: {:error, "#{name} is a #{type}"}

  defp read_number(input, text) do
    case Float.parse(text) do
      {number, ""} -> {:ok, whole(number)}
      _other -> {:error, "#{input.name} is a number"}
    end
  end

  defp whole(number) when number == round(number), do: round(number)
  defp whole(number), do: number
end
