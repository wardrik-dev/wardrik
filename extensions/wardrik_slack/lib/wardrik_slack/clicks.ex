defmodule WardrikSlack.Clicks do
  @moduledoc """
  Handles a press of a button on a surface that `WardrikSlack.Surfaces` laid out.

    * The surface is read again from the room's saved state, with `Wardrik.Chat.Replies.find_surface/2`.
    * What the person entered in the message's inputs is written into the surface's data model,
      at the path each input is bound to.
    * The button's action is built as `WardrikA2UI.Action.build/3` builds it, so its context
      carries what the person entered. A check that fails is shown to the person alone, and the
      agent gets nothing.
    * The thread gets a message saying who clicked what, and the agent gets the action as that
      message, as a click on the dashboard sends it.

  A change to an input sends nothing on its own. Slack sends it with the next press.
  """

  alias Wardrik.Chat.Inbound
  alias Wardrik.Chat.Workspace
  alias WardrikA2UI.Action
  alias WardrikA2UI.Conversion
  alias WardrikA2UI.Scope
  alias WardrikA2UI.Surface
  alias WardrikSlack.API
  alias WardrikSlack.Blocks
  alias WardrikSlack.Messages
  alias WardrikSlack.Surfaces

  @doc "Handles a press on a surface. A change to one of its inputs needs nothing."
  @spec answer(Workspace.t(), map()) :: :ok
  def answer(_workspace, %{"actions" => [%{"value" => "link"} | _rest]}), do: :ok

  def answer(workspace, %{"actions" => [%{"action_id" => action} = pressed | _rest]} = payload) do
    if String.starts_with?(action, Surfaces.act()),
      do: press(workspace, payload, pressed),
      else: :ok
  end

  defp press(workspace, payload, %{"value" => value} = pressed) do
    button = JSON.decode!(value)
    room = get_in(payload, ["channel", "id"])

    found =
      Wardrik.Chat.Replies.find_surface(workspace,
        room: room,
        agent: button["a"],
        conversation: button["c"],
        surface: button["s"]
      )

    with {:ok, messages} <- found,
         {:ok, surface} <- Surfaces.build(messages),
         entered = enter(surface, payload),
         {:ok, component} <- Surface.fetch_component(entered, button["id"]),
         scope = %{Scope.root(entered) | path: button["p"], indexes: button["i"]},
         {:ok, %{"action" => action}} <- Action.build(scope, component) do
      data = share_data(entered)
      ask(workspace, payload, describe(action, pressed), {action, data})
    else
      {:error, error} ->
        tell(workspace, payload, error.message)

      _gone ->
        tell(workspace, payload, "This surface is no longer shown, so the click went nowhere.")
    end
  end

  defp enter(surface, payload) do
    payload
    |> Map.get("state", %{})
    |> Map.get("values", %{})
    |> Map.values()
    |> Enum.flat_map(&Map.to_list/1)
    |> Enum.reduce(surface, &put_entered/2)
  end

  defp put_entered({action, entered}, surface) do
    case String.split(action, ":", parts: 2) do
      [kind, "/" <> _rest = path] -> Surface.put_data(surface, path, read(kind, entered))
      _other -> surface
    end
  end

  defp read("text", %{"value" => value}) when is_binary(value), do: value
  defp read("text", _entered), do: ""
  defp read("number", entered), do: Conversion.to_number(entered["value"])
  defp read("flag", entered), do: Map.get(entered, "selected_options", []) != []
  defp read("choice", %{"selected_options" => options}), do: Enum.map(options, & &1["value"])
  defp read("choice", %{"selected_option" => %{"value" => value}}), do: [value]
  defp read("choice", _entered), do: []
  defp read("date", %{"selected_date" => date}) when is_binary(date), do: date
  defp read("date", _entered), do: ""
  defp read("time", %{"selected_time" => time}) when is_binary(time), do: time
  defp read("time", _entered), do: ""

  defp read("datetime", %{"selected_date_time" => time}) when is_integer(time) do
    time
    |> DateTime.from_unix!()
    |> DateTime.to_iso8601()
  end

  defp read("datetime", _entered), do: ""

  defp share_data(%Surface{send_data_model: true, data: data}), do: data
  defp share_data(_surface), do: nil

  defp ask(workspace, payload, clicked, {action, data}) do
    user = get_in(payload, ["user", "id"])
    message = payload["message"]
    thread = message["thread_ts"] || message["ts"]
    room = get_in(payload, ["channel", "id"])
    said = "<@#{user}> #{clicked}"

    with {:ok, %{"ts" => ts}} <- API.post_in_thread(workspace, room, thread, said) do
      inbound = %Inbound{
        room: room,
        thread: thread,
        id: ts,
        sender: Messages.sender(workspace, user),
        text: said,
        mentioned?: true,
        action: action,
        data_model: data
      }

      case Wardrik.Chat.answer_inbound(workspace, inbound) do
        {:error, why} -> tell(workspace, payload, why)
        _asked -> :ok
      end
    end

    :ok
  end

  defp describe(%{"userMessage" => said}, _pressed) when is_binary(said), do: "clicked: " <> said
  defp describe(_action, %{"text" => %{"text" => label}}), do: "clicked *#{label}*."

  defp tell(workspace, payload, text) do
    API.respond(
      payload["response_url"],
      Blocks.ephemeral(text),
      API.req_options(workspace.channel)
    )
  end
end
