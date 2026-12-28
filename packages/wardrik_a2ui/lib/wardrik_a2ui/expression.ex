defmodule WardrikA2UI.Expression do
  @moduledoc """
  Resolves a component's dynamic values in a scope: literals, `{"@path": ...}` bindings and
  `{"@call": ...}` function calls.

      surface = WardrikA2UI.Surface.new("card", catalogs, data: %{"name" => "Ana"})
      scope = WardrikA2UI.Scope.root(surface)
      WardrikA2UI.Expression.evaluate(scope, %{"@call" => "formatString", "args" => %{"value" => "Hi ${/name}"}})
      #=> {:ok, "Hi Ana"}

    * A path that holds nothing resolves to `nil`, so a surface renders while its data streams in.
    * A call names a function of the surface's catalog, or of the catalog in its `catalogId`.
    * `openUrl` is refused here: it runs only when a person clicks.
    * Expressions nest at most 100 deep.

  `read/2` returns the value, or `nil` when it can't be resolved. A2UI's spec
  resolves failed bindings to null.
  """

  alias WardrikA2UI.Error
  alias WardrikA2UI.Functions
  alias WardrikA2UI.Pointer
  alias WardrikA2UI.Scope
  alias WardrikA2UI.Template

  @max_depth 100

  @doc "Resolves `value` in `scope`."
  @spec evaluate(Scope.t(), term()) :: {:ok, term()} | {:error, Error.t()}
  def evaluate(%Scope{} = scope, value) do
    scope
    |> evaluate_at(value, 0)
    |> name_surface(scope)
  end

  @doc "Resolves `value` in `scope`, or returns `nil` when it can't be resolved."
  @spec read(Scope.t(), term()) :: term()
  def read(%Scope{} = scope, value) do
    case evaluate(scope, value) do
      {:ok, resolved} -> resolved
      {:error, _error} -> nil
    end
  end

  @doc """
  Runs a component's `@checks` and returns the ones that fail. Each one is a validation result with
  a `"message"` and a `"severity"`.
  """
  @spec check(Scope.t(), [map()]) :: [map()]
  def check(%Scope{} = scope, rules), do: Enum.flat_map(rules, &run_rule(scope, &1))

  defp evaluate_at(_scope, _value, depth) when depth > @max_depth,
    do: {:error, refuse("The expression nests more than #{@max_depth} deep.")}

  defp evaluate_at(scope, %{"@path" => path}, _depth) do
    absolute = Scope.locate(scope, path)

    case Pointer.fetch(scope.surface.data, absolute) do
      {:ok, value} -> {:ok, value}
      :error -> {:ok, nil}
    end
  end

  defp evaluate_at(scope, %{"@call" => name} = call, depth),
    do: run_call(scope, name, call, depth + 1)

  defp evaluate_at(scope, values, depth) when is_list(values),
    do: evaluate_all(scope, values, depth + 1)

  defp evaluate_at(_scope, literal, _depth), do: {:ok, literal}

  defp evaluate_all(scope, values, depth) do
    values
    |> Enum.reduce_while({:ok, []}, fn value, {:ok, resolved} ->
      case evaluate_at(scope, value, depth) do
        {:ok, item} -> {:cont, {:ok, [item | resolved]}}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
    |> reverse_resolved()
  end

  defp reverse_resolved({:ok, resolved}), do: {:ok, Enum.reverse(resolved)}
  defp reverse_resolved(error), do: error

  defp run_call(%Scope{indexes: []}, "@index", _call, _depth),
    do: {:error, refuse("@index is only available inside a template.")}

  defp run_call(scope, "@index", call, depth) do
    [index | _outer] = scope.indexes
    args = Map.get(call, "args", %{})

    with {:ok, resolved} <- evaluate_args(scope, args, depth) do
      offset =
        resolved
        |> Map.get("offset", 0)
        |> WardrikA2UI.Conversion.to_number()

      {:ok, index + offset}
    end
  end

  defp run_call(_scope, "openUrl", _call, _depth),
    do: {:error, refuse("openUrl runs only when a person clicks.")}

  defp run_call(scope, name, call, depth) do
    args = Map.get(call, "args", %{})

    with :ok <- find_function(scope, name, call),
         {:ok, args} <- evaluate_args(scope, args, depth),
         do: apply_function(scope, name, args, depth)
  end

  defp find_function(scope, name, call) do
    catalog_id = Map.get(call, "catalogId", scope.surface.catalog_id)

    case Map.fetch(scope.surface.catalogs, catalog_id) do
      {:ok, catalog} -> find_in_catalog(catalog, name)
      :error -> {:error, refuse("The catalog #{catalog_id} isn't available.")}
    end
  end

  defp find_in_catalog(catalog, name) do
    case MapSet.member?(catalog.functions, name) do
      true -> :ok
      false -> {:error, refuse("#{catalog.id} has no function #{name}.")}
    end
  end

  defp evaluate_args(scope, args, depth) do
    Enum.reduce_while(args, {:ok, %{}}, fn {key, value}, {:ok, resolved} ->
      case evaluate_at(scope, value, depth) do
        {:ok, item} -> {:cont, {:ok, Map.put(resolved, key, item)}}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp apply_function(scope, "formatString", %{"value" => template}, depth) do
    with {:ok, parts} <- parse_template(template),
         {:ok, values} <- evaluate_all(scope, parts, depth) do
      {:ok, Enum.map_join(values, &WardrikA2UI.Conversion.to_text/1)}
    end
  end

  defp apply_function(_scope, name, args, _depth) do
    case Functions.call(name, args) do
      {:ok, value} -> {:ok, value}
      {:error, message} -> {:error, refuse(message)}
    end
  end

  defp parse_template(template) do
    template
    |> WardrikA2UI.Conversion.to_text()
    |> Template.parse()
    |> case do
      {:ok, parts} -> {:ok, parts}
      {:error, message} -> {:error, refuse(message)}
    end
  end

  defp run_rule(scope, %{"condition" => condition} = rule) do
    message = Map.get(rule, "message")

    scope
    |> evaluate(condition)
    |> read_result()
    |> fail_rule(condition, message)
  end

  defp read_result({:ok, %{"valid" => valid} = result}) when is_boolean(valid), do: result
  defp read_result({:ok, value}), do: %{"valid" => WardrikA2UI.Conversion.to_boolean(value)}
  defp read_result({:error, error}), do: %{"valid" => false, "message" => error.message}

  defp fail_rule(%{"valid" => true}, _condition, _message), do: []

  defp fail_rule(result, %{"@path" => _path}, message),
    do: [complete_result(result, [result["message"], message])]

  defp fail_rule(result, _call, message),
    do: [complete_result(result, [message, result["message"]])]

  defp complete_result(result, messages) do
    message = Enum.find(messages, "This value isn't valid.", &is_binary/1)

    result
    |> Map.put("message", message)
    |> Map.put_new("severity", "error")
  end

  defp name_surface({:error, error}, scope),
    do: {:error, %{error | surface_id: scope.surface.id}}

  defp name_surface(resolved, _scope), do: resolved

  defp refuse(message), do: %Error{code: "EXPRESSION_ERROR", message: message}
end
