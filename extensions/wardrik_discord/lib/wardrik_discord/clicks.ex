defmodule WardrikDiscord.Clicks do
  @moduledoc """
  Handles what a person does on a surface that `WardrikDiscord.Surfaces` laid out.

    * A choice from a menu is kept for the surface, and the message shows it.
    * **Fill in** opens a form with the surface's text, number and date inputs. What the person
      submits is kept for the surface, and the message shows it.
    * A press of a button reads the surface again with `Wardrik.Chat.Replies.find_surface/2`,
      writes what the person chose and filled in into its data model, and builds the button's
      action as `WardrikA2UI.Action.build/3` builds it. A check that fails is shown to the person
      alone, and the agent gets nothing. Otherwise the thread gets a message saying who clicked
      what, and the agent gets the action as that message, as a click on the dashboard sends it.

  What a person chose or filled in is kept until a button sends it, for everyone in the thread.
  """

  alias Wardrik.Chat.Inbound
  alias Wardrik.Chat.Workspace
  alias WardrikA2UI.Action
  alias WardrikA2UI.Conversion
  alias WardrikA2UI.Scope
  alias WardrikA2UI.Surface
  alias WardrikDiscord.API
  alias WardrikDiscord.Interaction
  alias WardrikDiscord.Payloads
  alias WardrikDiscord.Surfaces
  alias WardrikDiscord.Text

  @form 5
  @gone "This surface is no longer shown, so the click went nowhere."

  @doc "Handles a press of a surface's button, a choice from its menu, or its submitted form."
  @spec answer(Workspace.t(), map(), keyword()) :: :ok | :ignored
  def answer(workspace, %{"data" => %{"custom_id" => custom_id}} = interaction, _opts) do
    case read_custom_id(custom_id) do
      {:act, key} -> press(workspace, interaction, key)
      {:choose, key} -> choose(workspace, interaction, key)
      {:fill, key} -> fill(workspace, interaction, key)
      :unknown -> :ignored
    end
  end

  defp read_custom_id(custom_id) do
    cond do
      String.starts_with?(custom_id, Surfaces.act()) ->
        {:act, drop_prefix(custom_id, Surfaces.act())}

      String.starts_with?(custom_id, Surfaces.choose()) ->
        {:choose, drop_prefix(custom_id, Surfaces.choose())}

      String.starts_with?(custom_id, Surfaces.fill()) ->
        {:fill, drop_prefix(custom_id, Surfaces.fill())}

      true ->
        :unknown
    end
  end

  defp drop_prefix(custom_id, prefix),
    do: binary_part(custom_id, byte_size(prefix), byte_size(custom_id) - byte_size(prefix))

  defp press(workspace, interaction, key) do
    with {:ok, button} <- Payloads.fetch(workspace, key),
         place = read_place(button),
         {:ok, surface} <- find_entered(workspace, place),
         {:ok, component} <- Surface.fetch_component(surface, button["id"]),
         scope = %{Scope.root(surface) | path: button["p"], indexes: button["i"]},
         {:ok, %{"action" => action}} <- Action.build(scope, component) do
      :ok = Payloads.delete(workspace, Surfaces.key_entered(place))
      label = label_pressed(interaction)
      :ok = Interaction.acknowledge(workspace, interaction)
      ask(workspace, interaction, place, {describe(action, label), action, share_data(surface)})
    else
      {:error, error} -> Interaction.tell(workspace, interaction, error.message)
      _gone -> Interaction.tell(workspace, interaction, @gone)
    end
  end

  defp choose(workspace, interaction, key) do
    case Payloads.fetch(workspace, key) do
      {:ok, menu} ->
        values = get_in(interaction, ["data", "values"]) || []
        place = read_place(menu)
        enter(workspace, place, %{menu["path"] => read_choice(menu["k"], values)})
        show(workspace, interaction, place)

      :error ->
        Interaction.tell(workspace, interaction, @gone)
    end
  end

  defp fill(workspace, %{"type" => @form} = interaction, key) do
    case Payloads.fetch(workspace, key) do
      {:ok, form} -> submit(workspace, interaction, form)
      :error -> Interaction.tell(workspace, interaction, @gone)
    end
  end

  defp fill(workspace, interaction, key) do
    case Payloads.fetch(workspace, key) do
      {:ok, form} -> open_form(workspace, interaction, form, key)
      :error -> Interaction.tell(workspace, interaction, @gone)
    end
  end

  defp submit(workspace, interaction, form) do
    place = read_place(form)

    entered =
      form["f"]
      |> Enum.with_index()
      |> Map.new(fn {field, index} ->
        {field["path"], read_field(field["k"], Interaction.read_input(interaction, "f#{index}"))}
      end)

    enter(workspace, place, entered)
    show(workspace, interaction, place)
  end

  defp open_form(workspace, interaction, form, key) do
    entered = fetch_entered(workspace, read_place(form))

    inputs =
      form["f"]
      |> Enum.with_index()
      |> Enum.map(fn {field, index} -> build_input(field, index, entered) end)

    Interaction.open_form(workspace, interaction, %{
      custom_id: Surfaces.fill() <> key,
      title: "Fill in",
      components: inputs
    })
  end

  defp build_input(field, index, entered) do
    value =
      entered
      |> Map.get(field["path"], field["value"])
      |> Conversion.to_text()

    input =
      put_value(
        %{
          type: 4,
          custom_id: "f#{index}",
          style: if(field["long"], do: 2, else: 1),
          required: false
        },
        value
      )

    %{type: 18, label: Text.clip(field["label"], 45), component: input}
  end

  defp put_value(input, ""), do: input
  defp put_value(input, value), do: Map.put(input, :value, Text.clip(value, 4_000))

  defp read_choice("flag", values), do: values == ["true"]
  defp read_choice(_choice, values), do: values

  defp read_field("number", nil), do: nil
  defp read_field("number", value), do: Conversion.to_number(value)
  defp read_field(_kind, nil), do: ""
  defp read_field(_kind, value), do: value

  defp read_place(kept),
    do: %{agent: kept["a"], conversation: kept["c"], surface: kept["s"], room: kept["r"]}

  defp enter(workspace, place, values) do
    key = Surfaces.key_entered(place)

    entered =
      workspace
      |> fetch_entered(place)
      |> Map.merge(values)

    :ok = Payloads.put(workspace, key, entered)
  end

  defp fetch_entered(workspace, place) do
    case Payloads.fetch(workspace, Surfaces.key_entered(place)) do
      {:ok, entered} -> entered
      :error -> %{}
    end
  end

  defp find_entered(workspace, place) do
    found =
      Wardrik.Chat.Replies.find_surface(workspace,
        room: place.room,
        agent: place.agent,
        conversation: place.conversation,
        surface: place.surface
      )

    with {:ok, messages} <- found,
         {:ok, surface} <- Surfaces.build(messages) do
      entered = fetch_entered(workspace, place)

      {:ok,
       Enum.reduce(entered, surface, fn {path, value}, put ->
         Surface.put_data(put, path, value)
       end)}
    end
  end

  defp show(workspace, interaction, place) do
    case find_entered(workspace, place) do
      {:ok, surface} ->
        dashboard = workspace.channel.dashboard
        shown = Surfaces.message(workspace, surface, place, dashboard: dashboard)
        Interaction.update(workspace, interaction, shown)

      _gone ->
        Interaction.tell(workspace, interaction, @gone)
    end
  end

  defp share_data(%Surface{send_data_model: true, data: data}), do: data
  defp share_data(_surface), do: nil

  defp label_pressed(%{"data" => %{"custom_id" => custom_id}, "message" => message}) do
    message
    |> Map.get("components", [])
    |> Enum.flat_map(&Map.get(&1, "components", []))
    |> Enum.find_value("a button", &(&1["custom_id"] == custom_id && &1["label"]))
  end

  defp label_pressed(_interaction), do: "a button"

  defp describe(%{"userMessage" => said}, _label) when is_binary(said), do: "clicked: " <> said
  defp describe(_action, label), do: "clicked **#{Text.escape(label)}**."

  defp ask(workspace, interaction, place, {clicked, action, data}) do
    member = Interaction.member(interaction)
    channel = interaction["channel_id"]
    said = "<@#{member.id}> #{clicked}"

    with {:ok, %{"id" => id}} <- API.post_message(workspace, channel, %{content: said}) do
      inbound = %Inbound{
        room: place.room,
        thread: thread_of(place, channel),
        id: id,
        sender: member,
        text: said,
        mentioned?: true,
        direct?: place.room == channel and not Map.has_key?(interaction, "guild_id"),
        action: action,
        data_model: data
      }

      case Wardrik.Chat.answer_inbound(workspace, inbound) do
        {:error, why} -> API.post_message(workspace, channel, %{content: "⚠️ " <> why})
        _asked -> :ok
      end
    end

    :ok
  end

  defp thread_of(%{room: room}, room), do: room
  defp thread_of(_place, channel), do: channel
end
