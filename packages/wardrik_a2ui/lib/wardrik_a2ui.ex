defmodule WardrikA2UI do
  @moduledoc """
  Reads and checks user interfaces that agents describe as data. An agent sends messages that say
  "a card with a title and two buttons", and your app draws them with the components that it
  already has.

  The messages follow [A2UI](https://a2ui.org) 1.0. In a Phoenix app, you don't need to use this
  package yourself: `WardrikWeb.Surface` draws the messages, and agents send them with the tool
  `show`. Use this package to draw them somewhere else, such as in your own components or another
  chat app.

  It does the work that comes before drawing:

    * `validate/1` checks a message's envelope against A2UI's schema.
    * `WardrikA2UI.Surfaces` applies messages in order, and checks each component against its
      catalog.
    * `WardrikA2UI.Expression` resolves data bindings and function calls, and runs a component's
      checks.
    * `WardrikA2UI.Action` builds the `action` message a click sends back to the agent.
    * `WardrikA2UI.Surface.text/1` gives a surface's text, for places that can't draw it.

  `WardrikA2UI.Catalog.basic/0` is A2UI's basic catalog.
  """

  alias WardrikA2UI.Error

  @resolver [WardrikA2UI.Schemas, JSV.Resolver.Embedded]
  @message "https://a2ui.org/specification/v1_0/agent_to_renderer.json"
           |> WardrikA2UI.Schemas.fetch!()
           |> JSV.build!(resolver: @resolver)

  @doc """
  Checks that `message` is an A2UI 1.0 agent-to-renderer message. Its components are checked when
  they're applied, against their catalog. An error names the surface that the message names, if
  any. A message without `"version"` is refused with that reason, rather than with what the
  schema finds wrong in its kind.

      iex> WardrikA2UI.validate(%{"version" => "1.0", "deleteSurface" => %{"surfaceId" => "card"}})
      {:ok, %{"version" => "1.0", "deleteSurface" => %{"surfaceId" => "card"}}}
  """
  @spec validate(map()) :: {:ok, map()} | {:error, Error.t()}
  def validate(message) when not is_map_key(message, "version") do
    error = %Error{
      code: "VALIDATION_FAILED",
      message: ~s(The message has no "version". Give it "version": "1.0" beside its kind.),
      surface_id: name_surface(message)
    }

    {:error, error}
  end

  def validate(message) do
    case JSV.validate(message, @message) do
      {:ok, _cast} -> {:ok, message}
      {:error, error} -> {:error, %{Error.describe(error) | surface_id: name_surface(message)}}
    end
  end

  defp name_surface(message) do
    Enum.find_value(message, fn
      {_kind, %{"surfaceId" => id}} when is_binary(id) -> id
      _field -> nil
    end)
  end
end
