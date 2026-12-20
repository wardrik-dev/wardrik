defmodule WardrikA2UI.Error do
  @moduledoc """
  Why a message, a component or an expression was refused, in A2UI's terms.

    * `:code` - A2UI's error code, such as `"VALIDATION_FAILED"`, `"INTEGRITY_ERROR"`,
      `"CATALOG_NOT_FOUND"` or `"EXPRESSION_ERROR"`.
    * `:message` - one sentence that says what is wrong.
    * `:surface_id` - the surface the error is about, when there is one.
    * `:path` - the JSON Pointer to the field that failed, when there is one.

  `to_message/1` turns it into the `error` message a renderer sends to the agent.
  """

  @enforce_keys [:code, :message]
  defstruct [:code, :message, :surface_id, :path]

  @type t() :: %__MODULE__{
          code: String.t(),
          message: String.t(),
          surface_id: String.t() | nil,
          path: String.t() | nil
        }

  @doc """
  Describes why JSV refused a value: the deepest field that failed, and the reasons found there.
  """
  @spec describe(JSV.ValidationError.t()) :: t()
  def describe(error) do
    %{details: units} = JSV.normalize_error(error)
    leaves = Enum.flat_map(units, &collect_leaves/1)
    {location, _message} = Enum.max_by(leaves, fn {at, _message} -> String.length(at) end)

    reasons =
      leaves
      |> Enum.filter(fn {at, _message} -> at == location end)
      |> Enum.map(fn {_at, message} -> message end)
      |> Enum.uniq()
      |> Enum.join(", or ")

    path = String.trim_leading(location, "#")
    message = describe_place(path) <> " is invalid: #{reasons}."
    %__MODULE__{code: "VALIDATION_FAILED", message: message, path: path}
  end

  @doc "Returns the A2UI `error` message for `error`, to send to the agent."
  @spec to_message(t()) :: map()
  def to_message(%__MODULE__{} = error) do
    fields = %{
      "code" => error.code,
      "message" => error.message,
      "surfaceId" => error.surface_id,
      "path" => error.path
    }

    body = Map.reject(fields, fn {_key, value} -> is_nil(value) end)

    %{"version" => "1.0", "error" => body}
  end

  defp collect_leaves(%{errors: errors, instanceLocation: location}),
    do: Enum.flat_map(errors, &collect_leaves(&1, location))

  defp collect_leaves(%{details: [_ | _] = units}, _location),
    do: Enum.flat_map(units, &collect_leaves/1)

  defp collect_leaves(%{message: message}, location), do: [{location, message}]

  defp describe_place(""), do: "The value"
  defp describe_place(path), do: "The value at #{path}"
end
