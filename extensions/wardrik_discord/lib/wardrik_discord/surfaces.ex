defmodule WardrikDiscord.Surfaces do
  @moduledoc """
  Lays out a surface that an agent showed with the tool `show` as one Discord message. See
  `Wardrik.SurfaceTools`.

  A Discord message holds text, images and at most five rows of buttons and menus, so the
  components are laid out from the top down:

    * `Text` is Markdown, and a caption is small text.
    * `Row`, `Column`, `List` and `Card` lay out their children in turn. A `Card` ends with a
      blank line.
    * `Tabs` show each tab's title over its content, and a `Modal` its content under its trigger.
    * `Image` is an image under the text, at most ten. `Video` and `AudioPlayer` are links. An
      `Icon` is left out.
    * A `Chart` shows its title, each series' latest value, and a link to the conversation on the
      dashboard, when the channel's `:dashboard` is set.
    * A `Table` shows its title over its rows in fixed-width text, at most 20 rows.
    * A `KeyValue` shows its title, then each label and value on a line.
    * Buttons share rows of five. A button that opens a URL is a link button.
    * A `ChoicePicker` is a menu, and a `CheckBox` a menu of Yes and No, each on a row of its own.
    * A `TextField`, `DateTimeInput` or `Slider` shows its value, and a **Fill in** button opens a
      form with each of them, at most five.

  What a person chooses or fills in is kept for the surface, by `WardrikDiscord.Clicks`, and
  written into the surface's data model when they press a button. An input bound to nothing
  shows its value as text.
  """

  alias Wardrik.Chat.Workspace
  alias WardrikA2UI.Catalog
  alias WardrikA2UI.Conversion
  alias WardrikA2UI.Expression
  alias WardrikA2UI.KeyValue
  alias WardrikA2UI.Scope
  alias WardrikA2UI.Series
  alias WardrikA2UI.Surface
  alias WardrikA2UI.Table
  alias WardrikDiscord.Components
  alias WardrikDiscord.Payloads
  alias WardrikDiscord.Text

  @max_rows 5
  @max_buttons 5
  @max_images 10
  @max_options 25
  @max_fields 5
  @max_table_rows 20
  @max_grid 1_500
  @act "wardrik_a2ui_act:"
  @choose "wardrik_a2ui_choose:"
  @fill "wardrik_a2ui_fill:"

  @typedoc """
  Where a surface is shown: its conversation's agent, its conversation and its room, and the
  surface's ID once it's known.
  """
  @type place() :: %{
          required(:agent) => String.t(),
          required(:conversation) => String.t(),
          required(:room) => String.t(),
          optional(:surface) => String.t()
        }

  @doc """
  Applies `messages`, every A2UI message about one surface, oldest first.

  Returns `:deleted` when the messages delete the surface, and `:error` when they can't be
  applied, for example when the surface was changed before it was created.
  """
  @spec build([map()]) :: {:ok, Surface.t()} | :deleted | :error
  def build([]), do: :error

  def build([first | _rest] = messages) do
    id =
      first
      |> Map.values()
      |> Enum.find_value(&surface_id/1)

    [Catalog.wardrik(), Catalog.basic()]
    |> WardrikA2UI.Surfaces.new()
    |> apply_all(messages)
    |> fetch_built(id)
  end

  defp surface_id(%{"surfaceId" => id}), do: id
  defp surface_id(_value), do: nil

  defp apply_all(surfaces, messages) do
    Enum.reduce_while(messages, {:ok, surfaces}, fn message, {:ok, applied} ->
      case WardrikA2UI.Surfaces.apply(applied, message) do
        {:ok, next} -> {:cont, {:ok, next}}
        {:error, _error} -> {:halt, :error}
      end
    end)
  end

  defp fetch_built({:ok, surfaces}, id) do
    case WardrikA2UI.Surfaces.fetch(surfaces, id) do
      {:ok, surface} -> {:ok, surface}
      :error -> :deleted
    end
  end

  defp fetch_built(:error, _id), do: :error

  @doc """
  Returns the message that shows `surface` in `place`. Each button and menu keeps what it needs
  in `WardrikDiscord.Payloads`, under a key of the surface and the component, so showing the
  surface again keeps no more.

  ## Options

    * `:dashboard` - the URL of the dashboard's chat page, which a chart or a long table links
      to. No link unless set.
  """
  @spec message(Workspace.t(), Surface.t(), place(), keyword()) :: map()
  def message(workspace, %Surface{} = surface, place, opts \\ []) do
    place =
      Map.merge(place, %{
        surface: surface.id,
        workspace: workspace,
        link: link(opts[:dashboard], place)
      })

    pieces =
      surface
      |> Scope.root()
      |> draw("root", place)

    %{
      content: write_content(pieces),
      embeds: list_images(pieces),
      components: build_rows(pieces, place)
    }
  end

  @doc "Returns the key that what a person entered on the surface of `place` is kept under."
  @spec key_entered(place()) :: String.t()
  def key_entered(place), do: Payloads.key_for([place.conversation, place.surface, "entered"])

  @doc "Returns the prefix of a surface button's custom ID."
  @spec act() :: String.t()
  def act, do: @act

  @doc "Returns the prefix of a surface menu's custom ID."
  @spec choose() :: String.t()
  def choose, do: @choose

  @doc "Returns the prefix of the custom ID of a surface's **Fill in** button, and of its form."
  @spec fill() :: String.t()
  def fill, do: @fill

  defp link(nil, _place), do: nil

  defp link(dashboard, place) do
    path = URI.encode(place.agent, &URI.char_unreserved?/1)
    query = URI.encode_query(conversation: place.conversation)
    String.trim_trailing(dashboard, "/") <> "/" <> path <> "?" <> query
  end

  defp write_content(pieces) do
    for({:line, line} <- pieces, do: line)
    |> Enum.join("\n")
    |> String.trim()
    |> fill_content()
    |> Text.clip(2_000)
  end

  defp fill_content(""), do: "-# A surface"
  defp fill_content(content), do: content

  defp list_images(pieces) do
    for({:image, url} <- pieces, do: %{image: %{url: url}})
    |> Enum.take(@max_images)
  end

  defp build_rows(pieces, place) do
    menus = for {:menu, menu} <- pieces, do: Components.row([menu])
    buttons = for {:button, button} <- pieces, do: button
    fields = for {:field, field} <- pieces, do: field

    button_rows =
      (buttons ++ fill_button(fields, place))
      |> Enum.chunk_every(@max_buttons)
      |> Enum.map(&Components.row/1)

    Enum.take(menus ++ button_rows, @max_rows)
  end

  defp fill_button([], _place), do: []

  defp fill_button(fields, place) do
    key = Payloads.key_for([place.conversation, place.surface, "fill"])
    taken = Enum.take(fields, @max_fields)

    kept =
      place
      |> locate()
      |> Map.put("f", taken)

    :ok = Payloads.put(place.workspace, key, kept)
    [Components.button("Fill in", @fill <> key, :primary)]
  end

  defp locate(place),
    do: %{"a" => place.agent, "c" => place.conversation, "s" => place.surface, "r" => place.room}

  defp draw(scope, id, place) do
    case Surface.fetch_component(scope.surface, id) do
      {:ok, component} -> draw_component(scope, component, place)
      :error -> []
    end
  end

  defp draw_children(scope, refs, place) do
    scope
    |> Surface.children(refs)
    |> Enum.flat_map(fn {id, child} -> draw(child, id, place) end)
  end

  defp draw_component(scope, %{"component" => "Text"} = component, _place) do
    text = read_text(scope, component["text"])
    draw_text(component["variant"], text)
  end

  defp draw_component(scope, %{"component" => "Image"} = component, _place) do
    case read_url(scope, component["url"]) do
      nil -> []
      url -> [{:image, url}]
    end
  end

  defp draw_component(_scope, %{"component" => "Icon"}, _place), do: []

  defp draw_component(scope, %{"component" => kind} = component, _place)
       when kind in ["Video", "AudioPlayer"] do
    case read_url(scope, component["url"]) do
      nil -> []
      url -> [{:line, "[#{describe_media(kind)}](#{url})"}]
    end
  end

  defp draw_component(scope, %{"component" => kind} = component, place)
       when kind in ["Row", "Column", "List"],
       do: draw_children(scope, component["children"], place)

  defp draw_component(scope, %{"component" => "Card"} = component, place),
    do: draw_children(scope, component["child"], place) ++ [{:line, ""}]

  defp draw_component(scope, %{"component" => "Tabs"} = component, place) do
    Enum.flat_map(component["tabs"], fn tab ->
      title = read_text(scope, tab["title"])
      [{:line, "**#{Text.escape(title)}**"} | draw_children(scope, tab["child"], place)]
    end)
  end

  defp draw_component(scope, %{"component" => "Modal"} = component, place),
    do:
      draw_children(scope, component["trigger"], place) ++
        draw_children(scope, component["content"], place)

  defp draw_component(_scope, %{"component" => "Divider"}, _place), do: [{:line, ""}]

  defp draw_component(scope, %{"component" => "Chart"} = component, place) do
    title = read_text(scope, component["title"])
    unit = component["unit"]

    lines =
      scope
      |> Series.read(component)
      |> Enum.map(&describe_series(&1, unit))

    [title_line(title) | lines]
    |> Kernel.++(link_line(place, "See the chart on the dashboard"))
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(&{:line, &1})
  end

  defp draw_component(scope, %{"component" => "Table"} = component, place) do
    %Table{title: title, columns: columns, rows: rows} = Table.read(scope, component)
    {shown, left} = Enum.split(rows, @max_table_rows)

    grid =
      [Enum.map(columns, & &1.label) | shown]
      |> lay_grid(columns)
      |> Text.clip(@max_grid)

    [title_line(title), Text.code_block(grid)]
    |> Kernel.++(describe_left(left, place))
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(&{:line, &1})
  end

  defp draw_component(scope, %{"component" => "KeyValue"} = component, _place) do
    %KeyValue{title: title, items: items} = KeyValue.read(scope, component)
    lines = for {label, value} <- items, do: "**#{Text.escape(label)}**: #{Text.escape(value)}"

    [title_line(title) | lines]
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(&{:line, &1})
  end

  defp draw_component(scope, %{"component" => "Button"} = component, place) do
    label =
      scope
      |> label(component["child"])
      |> fill("Open")

    [{:button, draw_button(scope, component, label, place)}]
  end

  defp draw_component(scope, %{"component" => "ChoicePicker"} = component, place) do
    options =
      component["options"]
      |> Enum.take(@max_options)
      |> Enum.map(&draw_option(scope, &1))

    chosen = read_choices(scope, component["value"])
    multiple = component["variant"] == "multipleSelection"
    label = read_text(scope, component["label"])
    input = %{kind: "choice", multiple: multiple, options: options, chosen: chosen}
    draw_input(scope, component, label, input, place)
  end

  defp draw_component(scope, %{"component" => "CheckBox"} = component, place) do
    checked =
      scope
      |> Expression.read(component["value"])
      |> Conversion.to_boolean()

    label =
      scope
      |> read_text(component["label"])
      |> fill("Yes")

    options = [{"Yes", "true"}, {"No", "false"}]
    chosen = if checked, do: ["true"], else: ["false"]
    input = %{kind: "flag", multiple: false, options: options, chosen: chosen}
    draw_input(scope, component, label, input, place)
  end

  defp draw_component(scope, %{"component" => "TextField"} = component, place) do
    kind = if component["variant"] == "number", do: "number", else: "text"
    long = component["variant"] == "longText"
    draw_field(scope, component, %{kind: kind, long: long}, place)
  end

  defp draw_component(scope, %{"component" => "DateTimeInput"} = component, place),
    do: draw_field(scope, component, %{kind: choose_date(component), long: false}, place)

  defp draw_component(scope, %{"component" => "Slider"} = component, place),
    do: draw_field(scope, component, %{kind: "number", long: false}, place)

  defp draw_component(_scope, _component, _place), do: []

  defp draw_text("caption", ""), do: []
  defp draw_text("caption", text), do: [{:line, "-# " <> Text.escape(text)}]
  defp draw_text(_variant, ""), do: []
  defp draw_text(_variant, text), do: [{:line, text}]

  defp describe_media("Video"), do: "Watch the video"
  defp describe_media("AudioPlayer"), do: "Play the audio"

  defp describe_series(%Series{label: label, points: []}, _unit),
    do: "#{Text.escape(label)}: no data"

  defp describe_series(%Series{label: label, points: points}, unit) do
    {_time, value} = List.last(points)
    "#{Text.escape(label)}: #{value}#{describe_unit(unit)}"
  end

  defp describe_unit(nil), do: ""
  defp describe_unit(unit), do: " " <> Text.escape(unit)

  defp title_line(""), do: ""
  defp title_line(title), do: "**#{Text.escape(title)}**"

  defp lay_grid(lines, columns) do
    widths =
      lines
      |> Enum.map(fn cells -> Enum.map(cells, &String.length/1) end)
      |> Enum.zip_with(&Enum.max/1)

    Enum.map_join(lines, "\n", &lay_line(&1, widths, columns))
  end

  defp lay_line(cells, widths, columns) do
    [cells, widths, columns]
    |> Enum.zip_with(fn [cell, width, column] -> pad(cell, width, column.align) end)
    |> Enum.join("  ")
    |> String.trim_trailing()
  end

  defp pad(cell, width, :end), do: String.pad_leading(cell, width)
  defp pad(cell, width, :start), do: String.pad_trailing(cell, width)

  defp describe_left([], _place), do: []

  defp describe_left(left, place),
    do: [
      "And #{length(left)} more rows." | link_line(place, "See the whole table on the dashboard")
    ]

  defp link_line(%{link: nil}, _label), do: []
  defp link_line(%{link: link}, label), do: ["[#{label}](#{link})"]

  defp draw_button(scope, component, label, place) do
    case read_link(scope, component["action"]) do
      nil ->
        name = name(scope, component)
        key = Payloads.key_for([place.conversation, place.surface, "act", name])

        button =
          place
          |> locate()
          |> Map.merge(%{"id" => component["id"], "p" => scope.path, "i" => scope.indexes})

        :ok = Payloads.put(place.workspace, key, button)
        Components.button(label, @act <> key, style(component["variant"]))

      url ->
        Components.link(label, url)
    end
  end

  defp style("primary"), do: :primary
  defp style(_variant), do: :secondary

  defp draw_input(scope, component, label, input, place) do
    case locate_binding(scope, component["value"]) do
      nil ->
        shown = read_shown(scope, component["value"])
        [{:line, describe_value(label, shown)}]

      path ->
        key = Payloads.key_for([place.conversation, place.surface, "choose", path])

        kept =
          place
          |> locate()
          |> Map.merge(%{"k" => input.kind, "path" => path})

        :ok = Payloads.put(place.workspace, key, kept)

        options =
          for {text, value} <- input.options,
              do: %{label: Text.clip(text, 100), value: value, default: value in input.chosen}

        placeholder = fill(label, "Choose")

        menu = %{
          type: 3,
          custom_id: @choose <> key,
          placeholder: Text.clip(placeholder, 150),
          options: options,
          min_values: if(input.multiple, do: 0, else: 1),
          max_values: if(input.multiple, do: length(options), else: 1)
        }

        [{:menu, menu}]
    end
  end

  defp draw_field(scope, component, field, _place) do
    label = read_text(scope, component["label"])
    shown = read_shown(scope, component["value"])
    line = {:line, describe_value(label, shown)}

    case locate_binding(scope, component["value"]) do
      nil ->
        [line]

      path ->
        kept = %{
          "k" => field.kind,
          "path" => path,
          "label" => fill(label, "Value"),
          "value" => shown,
          "long" => field.long
        }

        [line, {:field, kept}]
    end
  end

  defp describe_value(label, shown),
    do: "**#{Text.escape(fill(label, "Value"))}**: #{fill(Text.escape(shown), "-")}"

  defp draw_option(scope, option) do
    label = read_text(scope, option["label"])
    {fill(label, option["value"]), option["value"]}
  end

  defp choose_date(%{"enableDate" => true, "enableTime" => true}), do: "datetime"
  defp choose_date(%{"enableTime" => true}), do: "time"
  defp choose_date(_component), do: "date"

  defp label(scope, refs) do
    scope
    |> Surface.children(refs)
    |> Enum.map_join(" ", fn {id, child} -> label_one(child, id) end)
    |> String.trim()
  end

  defp label_one(scope, id) do
    case Surface.fetch_component(scope.surface, id) do
      {:ok, %{"component" => "Text"} = component} -> read_text(scope, component["text"])
      {:ok, %{"children" => refs}} -> label(scope, refs)
      {:ok, %{"child" => refs}} -> label(scope, refs)
      _other -> ""
    end
  end

  defp name(scope, component) do
    indexes = Enum.reverse(scope.indexes)
    Enum.join([component["id"] | indexes], "-")
  end

  defp read_shown(scope, value) do
    scope
    |> Expression.read(value)
    |> List.wrap()
    |> Enum.map_join(", ", &Conversion.to_text/1)
  end

  defp read_text(_scope, nil), do: ""

  defp read_text(scope, value) do
    scope
    |> Expression.read(value)
    |> Conversion.to_text()
  end

  defp read_url(scope, value) do
    url = read_text(scope, value)
    if String.match?(url, ~r{\Ahttps?://}i), do: url
  end

  defp read_link(scope, %{"functionCall" => %{"@call" => "openUrl", "args" => %{"url" => url}}}),
    do: read_url(scope, url)

  defp read_link(_scope, _action), do: nil

  defp read_choices(scope, value) do
    case Expression.read(scope, value) do
      chosen when is_list(chosen) -> Enum.map(chosen, &Conversion.to_text/1)
      chosen when is_boolean(chosen) -> [to_string(chosen)]
      _none -> []
    end
  end

  defp locate_binding(scope, %{"@path" => path}), do: Scope.locate(scope, path)
  defp locate_binding(_scope, _value), do: nil

  defp fill("", fallback), do: fallback
  defp fill(text, _fallback), do: text
end
