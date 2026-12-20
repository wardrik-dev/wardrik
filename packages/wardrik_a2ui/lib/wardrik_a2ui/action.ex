defmodule WardrikA2UI.Action do
  @moduledoc """
  Builds the `action` message that goes to the agent when a person clicks a component whose
  `action` has an `event`.

  The event's `context` and `userMessage` are resolved in the component's scope, so they carry what
  the person entered. A component whose `action` has a `functionCall` runs in the renderer instead,
  and sends nothing.
  """

  alias WardrikA2UI.Error
  alias WardrikA2UI.Expression
  alias WardrikA2UI.Scope

  @doc """
  Returns the `action` message for `component`, clicked now.

  It's refused while one of the component's `@checks` fails.

  ## Options

    * `:at` - when the person clicked, as a `DateTime`. Defaults to now.
  """
  @spec build(Scope.t(), map(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def build(scope, component, opts \\ [])

  def build(%Scope{} = scope, %{"action" => %{"event" => event}} = component, opts) do
    at = Keyword.get_lazy(opts, :at, &DateTime.utc_now/0)
    rules = Map.get(component, "@checks", [])
    failures = Expression.check(scope, rules)

    with :ok <- refuse_failures(scope, failures) do
      context = Map.get(event, "context", %{})

      body =
        %{
          "name" => event["name"],
          "surfaceId" => scope.surface.id,
          "sourceComponentId" => component["id"],
          "timestamp" => DateTime.to_iso8601(at),
          "context" => resolve_context(scope, context)
        }
        |> put_user_message(scope, event)
        |> put_catalog(scope, component)

      {:ok, %{"version" => "1.0", "action" => body}}
    end
  end

  def build(%Scope{} = scope, component, _opts) do
    {:error,
     %Error{
       code: "VALIDATION_FAILED",
       message: "The component #{component["id"]} has no event to send.",
       surface_id: scope.surface.id
     }}
  end

  defp refuse_failures(_scope, []), do: :ok

  defp refuse_failures(scope, [%{"message" => message} | _rest]),
    do:
      {:error, %Error{code: "VALIDATION_FAILED", message: message, surface_id: scope.surface.id}}

  defp resolve_context(scope, context),
    do: Map.new(context, fn {key, value} -> {key, Expression.read(scope, value)} end)

  defp put_user_message(body, scope, %{"userMessage" => message}) do
    text =
      scope
      |> Expression.read(message)
      |> WardrikA2UI.Conversion.to_text()

    Map.put(body, "userMessage", text)
  end

  defp put_user_message(body, _scope, _event), do: body

  defp put_catalog(body, %Scope{surface: %{catalog_id: default}}, %{"@catalogId" => catalog_id})
       when catalog_id != default,
       do: Map.put(body, "catalogId", catalog_id)

  defp put_catalog(body, _scope, _component), do: body
end
