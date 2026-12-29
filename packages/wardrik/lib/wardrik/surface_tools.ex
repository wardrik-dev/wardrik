defmodule Wardrik.SurfaceTools do
  @moduledoc """
  Lets an agent show a person a form, a card, buttons, a list or a chart in the chat, instead of
  only text. For example, an agent that books travel can show three flights with a button on each.

  The agent calls the tool `show` with a description of what to draw, in the format
  [A2UI](https://a2ui.org) 1.0. The dashboard in `wardrik_web` draws it, and so do the chat apps
  that support it. When the person presses a button, the agent gets a message that says so.

  An agent gets it when its definition lists it in `tools`: see [Define agents](definitions.md).
  `Wardrik.Views.Timeline` holds what an agent showed, for your page to draw.

    * The messages use Wardrik's catalog, which `WardrikA2UI.Catalog.wardrik/0` describes, or A2UI's
      basic catalog.
    * `show` checks every message before anything is shown, and refuses the call with the reason
      and the path of the first message that's wrong, so the model can fix it.
    * A later call with the same `surfaceId` changes that surface where it is.
    * The messages stay in the call's arguments, and the answer the model reads names only the
      surfaces. `WardrikWeb` draws them in the conversation, and a chat channel in its thread.
    * A click on a button whose action has an event comes back to the agent as the person's
      message. See `agent.ask`.
    * An input keeps what the person enters only when its value is bound to the data model. The
      answer warns the model about each input whose value is fixed, without refusing the call.
    * `show` is in the group `ui`, so an agent with `Wardrik.ToolGroups` opens it when it needs it.

  Every agent gets this capability.
  """

  @behaviour Wardrik.Capability

  alias Wardrik.Tool
  alias WardrikA2UI.Catalog
  alias WardrikA2UI.Error
  alias WardrikA2UI.Surfaces

  @inputs ~w(TextField CheckBox ChoicePicker DateTimeInput Slider)
  @note "The person sees the surfaces in the chat, on the dashboard or in their chat app."

  @impl Wardrik.Capability
  def tools(_context, _opts), do: [show()]

  defp show do
    catalog = Catalog.wardrik()

    Tool.new!(
      name: "show",
      description: describe(catalog),
      schema: %{
        "type" => "object",
        "properties" => %{
          "messages" => %{
            "type" => "array",
            "minItems" => 1,
            "items" => %{"type" => "object"},
            "description" => "A2UI 1.0 messages, applied in order"
          }
        },
        "required" => ["messages"]
      },
      run: fn %{"messages" => messages}, _context -> check(messages) end,
      group: Tool.Group.new("ui", summary: "Show the person cards, forms, buttons and charts."),
      annotations: [read_only: true]
    )
  end

  defp describe(catalog) do
    """
    Show the person a small UI in the chat, such as a card, a form, buttons, a list or a chart, with A2UI 1.0 messages. Start a surface with createSurface, with catalogId #{catalog.id}, then send updateComponents with a component whose id is root. Component IDs are identifiers such as orderCard, without hyphens. To change a surface you showed before, call show again with its surfaceId: updateDataModel changes its data, and updateComponents replaces components by ID. When the person clicks a button whose action has an event, you get the action as their message.

    An input (TextField, CheckBox, ChoicePicker, DateTimeInput or Slider) keeps what the person enters only when its value is bound to the data model, such as "value": {"@path": "/form/replicas"}, with the starting value in dataModel. With sendDataModel, a click sends you what they entered. An input with a fixed value, such as "value": 1, shows that value and never changes. Give the button that submits a form "variant": "primary".

    The messages, each with "version": "1.0":
    {"version": "1.0", "createSurface": {"surfaceId": "order", "catalogId": "#{catalog.id}", "dataModel": {...}, "sendDataModel": true, "components": [...]}} - dataModel, sendDataModel and components are optional. With sendDataModel, a click also sends you the surface's data model.
    {"version": "1.0", "updateComponents": {"surfaceId": "order", "components": [...]}}
    {"version": "1.0", "updateDataModel": {"surfaceId": "order", "path": "/title", "value": "Order A-1043"}} - path is a JSON Pointer, and leaving it out replaces the whole data model. A null value removes the key.
    {"version": "1.0", "deleteSurface": {"surfaceId": "order"}}

    #{catalog.instructions}

    #{catalog.reference}
    """
  end

  @doc """
  Checks `messages` in order. Returns the IDs of the surfaces they show, or the first refusal as
  text that names the message and the path.
  """
  @spec check([map()]) :: {:ok, map()} | {:error, String.t()}
  def check(messages) do
    surfaces = Surfaces.new([Catalog.wardrik(), Catalog.basic()])

    messages
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, surfaces}, &check_message/2)
    |> answer(messages)
  end

  defp check_message({message, index}, {:ok, surfaces}) do
    case Surfaces.apply(surfaces, message) do
      {:ok, applied} -> {:cont, {:ok, applied}}
      {:error, %Error{code: "SURFACE_NOT_FOUND"}} -> check_alone(message, index, surfaces)
      {:error, error} -> {:halt, {:error, describe_refusal(error, index)}}
    end
  end

  defp check_alone(%{"updateComponents" => %{"components" => components}}, index, surfaces) do
    catalog = Catalog.wardrik()

    components
    |> Enum.with_index()
    |> Enum.find_value({:cont, {:ok, surfaces}}, fn {component, place} ->
      refuse_component(Catalog.check(catalog, component), index, place)
    end)
  end

  defp check_alone(_message, _index, surfaces), do: {:cont, {:ok, surfaces}}

  defp refuse_component(:ok, _index, _place), do: nil

  defp refuse_component({:error, %Error{path: path} = error}, index, place) do
    placed = %{error | path: "/updateComponents/components/#{place}#{path}"}
    {:halt, {:error, describe_refusal(placed, index)}}
  end

  defp describe_refusal(%Error{path: nil, message: message}, index),
    do: "Message #{index} was refused: #{message}"

  defp describe_refusal(%Error{path: path, message: message}, index),
    do: "Message #{index} was refused at #{path}: #{message}"

  defp answer({:error, reason}, _messages), do: {:error, reason}

  defp answer({:ok, _surfaces}, messages) do
    ids =
      messages
      |> Enum.flat_map(&Map.values/1)
      |> Enum.flat_map(&list_surface_id/1)
      |> Enum.uniq()

    fixed = list_fixed(messages)
    {:ok, warn_fixed(%{"surfaces" => ids, "note" => @note}, fixed)}
  end

  defp list_fixed(messages) do
    for message <- messages,
        {kind, %{"components" => components}} <- message,
        kind in ["createSurface", "updateComponents"],
        %{"component" => name, "id" => id} = component <- components,
        name in @inputs,
        not match?(%{"value" => %{"@path" => _path}}, component),
        do: id
  end

  defp warn_fixed(answer, []), do: answer

  defp warn_fixed(answer, ids) do
    named = Enum.join(ids, ", ")

    warning =
      "These inputs have a fixed value, so what the person enters in them never comes back: " <>
        ~s(#{named}. Bind each value to the data model, ) <>
        ~s(such as "value": {"@path": "/form/name"}, ) <>
        "and show the surface again."

    Map.put(answer, "warning", warning)
  end

  defp list_surface_id(%{"surfaceId" => id}) when is_binary(id), do: [id]
  defp list_surface_id(_body), do: []
end
