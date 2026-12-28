defmodule WardrikSlack.Surfaces do
  @moduledoc """
  Lays out a surface that an agent showed with the tool `show` as one Slack message. See
  `Wardrik.SurfaceTools`.

  Slack's blocks don't nest, so the components are laid out from the top down:

    * `Text` is Markdown, and a caption is small text.
    * `Row`, `Column`, `List` and `Card` lay out their children in turn. A `Card` ends with a line.
    * `Tabs` show each tab's title over its content, and a `Modal` its content under its trigger.
    * `Image` is an image, and `Video` and `AudioPlayer` are links. An `Icon` is left out.
    * A `Chart` shows its title, each series' latest value, and a link to the conversation on the
      dashboard, when the channel's `:dashboard` is set.
    * A `Table` shows its title over its rows in fixed-width text, at most 20 rows. A longer
      table says how many rows it leaves out, and links to the dashboard.
    * A `KeyValue` shows its title, then its labels and values as a section's fields, ten to a
      section.
    * Buttons next to each other share a row. A button that opens a URL is a link button.
    * `TextField` is a text or number input, `CheckBox` a checkbox, `ChoicePicker` radio buttons,
      checkboxes or a menu, `DateTimeInput` a date, time or date-and-time picker, and `Slider` a
      number input bounded to its range. A `ChoicePicker` takes one option unless its `variant` is
      `multipleSelection`. A `filterable` one is always a menu, which Slack filters as the person
      types.

  An input bound to the data model has its path in its action ID, so `WardrikSlack.Clicks` can write
  what the person entered back into the data model when they click a button. An input bound to
  nothing shows its value as text.
  """

  alias WardrikA2UI.Catalog
  alias WardrikA2UI.Conversion
  alias WardrikA2UI.Expression
  alias WardrikA2UI.KeyValue
  alias WardrikA2UI.Scope
  alias WardrikA2UI.Series
  alias WardrikA2UI.Surface
  alias WardrikA2UI.Table
  alias WardrikSlack.Blocks

  @max_blocks 50
  @max_buttons 25
  @max_options 100
  @max_listed 10
  @max_rows 20
  @max_grid 2_800
  @field "wardrik_a2ui_field"
  @act "wardrik_a2ui_act"

  @doc "Returns the action ID prefix of a surface's inputs, which `WardrikSlack.Clicks` reads."
  @spec field() :: String.t()
  def field, do: @field

  @doc "Returns the action ID prefix of a surface's buttons, which `WardrikSlack.Clicks` handles."
  @spec act() :: String.t()
  def act, do: @act

  @doc """
  Applies `messages`, every A2UI message about one surface, oldest first.

  Returns `:deleted` when the messages delete the surface, and `:error` when they can't be
  applied, for example when the surface was changed before it was created.
  """
  @spec build([map()]) :: {:ok, Surface.t()} | :deleted | :error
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
  Returns the message that shows `surface`.

  ## Options

    * `:agent` and `:conversation` - the conversation the surface is in, which its buttons carry.
    * `:dashboard` - the URL of the dashboard's chat page, which a chart links to. No link unless
      set.
  """
  @spec message(Surface.t(), keyword()) :: %{text: String.t(), blocks: [map()]}
  def message(%Surface{} = surface, opts) do
    place = %{
      surface: surface.id,
      agent: Keyword.fetch!(opts, :agent),
      conversation: Keyword.fetch!(opts, :conversation),
      link: link(opts[:dashboard], opts[:agent], opts[:conversation])
    }

    root = Scope.root(surface)

    blocks =
      root
      |> draw("root", place)
      |> join_buttons()
      |> Enum.take(@max_blocks)

    text =
      surface
      |> Surface.text()
      |> Blocks.clip(3_000)

    %{text: text, blocks: blocks}
  end

  defp link(nil, _agent, _conversation), do: nil

  defp link(dashboard, agent, conversation) do
    path = URI.encode(agent, &URI.char_unreserved?/1)
    query = URI.encode_query(conversation: conversation)
    String.trim_trailing(dashboard, "/") <> "/" <> path <> "?" <> query
  end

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
      nil ->
        []

      url ->
        alt = read_text(scope, component["description"])
        [{:block, %{type: "image", image_url: url, alt_text: fill(alt, "An image")}}]
    end
  end

  defp draw_component(_scope, %{"component" => "Icon"}, _place), do: []

  defp draw_component(scope, %{"component" => kind} = component, _place)
       when kind in ["Video", "AudioPlayer"] do
    case read_url(scope, component["url"]) do
      nil -> []
      url -> [{:block, Blocks.section("<#{url}|#{describe_media(kind)}>")}]
    end
  end

  defp draw_component(scope, %{"component" => kind} = component, place)
       when kind in ["Row", "Column", "List"],
       do: draw_children(scope, component["children"], place)

  defp draw_component(scope, %{"component" => "Card"} = component, place),
    do: draw_children(scope, component["child"], place) ++ [{:block, %{type: "divider"}}]

  defp draw_component(scope, %{"component" => "Tabs"} = component, place) do
    Enum.flat_map(component["tabs"], fn tab ->
      title = read_text(scope, tab["title"])

      [
        {:block, Blocks.section("*#{Blocks.escape(title)}*")}
        | draw_children(scope, tab["child"], place)
      ]
    end)
  end

  defp draw_component(scope, %{"component" => "Modal"} = component, place),
    do:
      draw_children(scope, component["trigger"], place) ++
        draw_children(scope, component["content"], place)

  defp draw_component(_scope, %{"component" => "Divider"}, _place),
    do: [{:block, %{type: "divider"}}]

  defp draw_component(scope, %{"component" => "Chart"} = component, place) do
    title = read_text(scope, component["title"])
    unit = component["unit"]

    lines =
      scope
      |> Series.read(component)
      |> Enum.map(&describe_series(&1, unit))

    text =
      ["*#{Blocks.escape(title)}*" | lines]
      |> Kernel.++(chart_link(place))
      |> Enum.join("\n")

    [{:block, Blocks.section(text)}]
  end

  defp draw_component(scope, %{"component" => "Table"} = component, place) do
    %Table{title: title, columns: columns, rows: rows} = Table.read(scope, component)
    {shown, left} = Enum.split(rows, @max_rows)

    grid =
      [Enum.map(columns, & &1.label) | shown]
      |> lay_grid(columns)
      |> Blocks.clip(@max_grid)

    text =
      [title_line(title), "```\n" <> grid <> "\n```"]
      |> Kernel.++(describe_left(left, place))
      |> Enum.reject(&(&1 == ""))
      |> Enum.join("\n")

    [{:block, Blocks.section(text)}]
  end

  defp draw_component(scope, %{"component" => "KeyValue"} = component, _place) do
    %KeyValue{title: title, items: items} = KeyValue.read(scope, component)

    fields =
      items
      |> Enum.map(&describe_item/1)
      |> Enum.chunk_every(10)
      |> Enum.map(&{:block, %{type: "section", fields: &1}})

    title
    |> title_line()
    |> place_title(fields)
  end

  defp draw_component(scope, %{"component" => "Button"} = component, place) do
    label =
      scope
      |> label(component["child"])
      |> fill("Open")
      |> Blocks.clip(75)

    [{:button, draw_button(scope, component, label, place)}]
  end

  defp draw_component(scope, %{"component" => "TextField"} = component, _place) do
    kind = if component["variant"] == "number", do: "number", else: "text"
    value = read_text(scope, component["value"])
    label = read_text(scope, component["label"])

    element =
      %{type: "plain_text_input", multiline: component["variant"] == "longText"}
      |> put_initial(:initial_value, value)
      |> put_placeholder(read_text(scope, component["placeholder"]))
      |> number_input(kind)

    draw_input(scope, component, kind, label, element)
  end

  defp draw_component(scope, %{"component" => "CheckBox"} = component, _place) do
    label =
      scope
      |> read_text(component["label"])
      |> fill("Yes")

    checked =
      scope
      |> Expression.read(component["value"])
      |> Conversion.to_boolean()

    option = %{text: plain(label, 75), value: "true"}
    element = %{type: "checkboxes", options: [option]}
    element = if checked, do: Map.put(element, :initial_options, [option]), else: element
    draw_input(scope, component, "flag", label, element)
  end

  defp draw_component(scope, %{"component" => "ChoicePicker"} = component, _place) do
    options =
      component["options"]
      |> Enum.take(@max_options)
      |> Enum.map(&draw_option(scope, &1))

    chosen = read_choices(scope, component["value"])
    picked = Enum.filter(options, &(&1.value in chosen))
    multiple = component["variant"] == "multipleSelection"
    listed = !component["filterable"] and length(options) <= @max_listed
    element = choose_picker(multiple, listed)

    element = put_choices(%{type: element, options: options}, multiple, picked)

    label = read_text(scope, component["label"])
    draw_input(scope, component, "choice", label, element)
  end

  defp draw_component(scope, %{"component" => "DateTimeInput"} = component, _place) do
    kind = choose_date(component)
    value = read_text(scope, component["value"])
    label = read_text(scope, component["label"])
    element = date_element(kind, value)
    draw_input(scope, component, kind, label, element)
  end

  defp draw_component(scope, %{"component" => "Slider"} = component, _place) do
    value =
      scope
      |> Expression.read(component["value"])
      |> Conversion.to_number()

    bounded = %{
      type: "number_input",
      is_decimal_allowed: true,
      min_value: to_string(Map.get(component, "min", 0)),
      max_value: to_string(component["max"])
    }

    element = put_initial(bounded, :initial_value, value && to_string(value))

    label = read_text(scope, component["label"])
    draw_input(scope, component, "number", label, element)
  end

  defp draw_component(_scope, _component, _place), do: []

  defp draw_text("caption", text) do
    block =
      text
      |> Blocks.escape()
      |> Blocks.context()

    [{:block, block}]
  end

  defp draw_text(_variant, ""), do: []
  defp draw_text(_variant, text), do: [{:block, Blocks.markdown(text)}]

  defp describe_media("Video"), do: "Watch the video"
  defp describe_media("AudioPlayer"), do: "Play the audio"

  defp describe_series(%Series{label: label, points: []}, _unit),
    do: "#{Blocks.escape(label)}: no data"

  defp describe_series(%Series{label: label, points: points}, unit) do
    {_time, value} = List.last(points)
    "#{Blocks.escape(label)}: #{value}#{describe_unit(unit)}"
  end

  defp describe_unit(nil), do: ""
  defp describe_unit(unit), do: " " <> Blocks.escape(unit)

  defp place_title("", blocks), do: blocks
  defp place_title(line, blocks), do: [{:block, Blocks.section(line)} | blocks]

  defp title_line(""), do: ""
  defp title_line(title), do: "*#{Blocks.escape(title)}*"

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
    |> String.replace("`", "'")
  end

  defp pad(cell, width, :end), do: String.pad_leading(cell, width)
  defp pad(cell, width, :start), do: String.pad_trailing(cell, width)

  defp describe_left([], _place), do: []
  defp describe_left(left, place), do: ["And #{length(left)} more rows." | table_link(place)]

  defp table_link(%{link: nil}), do: []
  defp table_link(%{link: link}), do: ["<#{link}|See the whole table on the dashboard>"]

  defp describe_item({label, value}) do
    text = "*#{Blocks.escape(label)}*\n#{Blocks.escape(value)}"
    %{type: "mrkdwn", text: Blocks.clip(text, 2_000)}
  end

  defp chart_link(%{link: nil}), do: []
  defp chart_link(%{link: link}), do: ["<#{link}|See the chart on the dashboard>"]

  defp draw_button(scope, component, label, place) do
    case read_link(scope, component["action"]) do
      nil ->
        value = %{
          "a" => place.agent,
          "c" => place.conversation,
          "s" => place.surface,
          "id" => component["id"],
          "p" => scope.path,
          "i" => scope.indexes
        }

        label
        |> Blocks.button(
          action_id: @act <> ":" <> name(scope, component),
          value: JSON.encode!(value)
        )
        |> put_style(component["variant"])

      url ->
        label
        |> Blocks.button(action_id: @act <> ":" <> name(scope, component), value: "link")
        |> Map.put(:url, url)
        |> put_style(component["variant"])
    end
  end

  defp put_style(button, "primary"), do: Map.put(button, :style, "primary")
  defp put_style(button, _variant), do: button

  defp draw_input(scope, component, kind, label, element) do
    case locate_binding(scope, component["value"]) do
      nil ->
        shown = read_shown(scope, component["value"])

        [
          {:block,
           Blocks.section(
             "*#{Blocks.escape(fill(label, "Value"))}*\n#{Blocks.escape(fill(shown, "-"))}"
           )}
        ]

      path ->
        input = %{
          type: "input",
          block_id: @field <> ":" <> name(scope, component),
          optional: true,
          label: plain(fill(label, "Value"), 2_000),
          element: Map.put(element, :action_id, kind <> ":" <> path)
        }

        [{:block, input}]
    end
  end

  defp draw_option(scope, option) do
    label = read_text(scope, option["label"])
    %{text: plain(fill(label, option["value"]), 75), value: option["value"]}
  end

  defp choose_picker(true, true), do: "checkboxes"
  defp choose_picker(true, false), do: "multi_static_select"
  defp choose_picker(false, true), do: "radio_buttons"
  defp choose_picker(false, false), do: "static_select"

  defp put_choices(element, _multiple, []), do: element
  defp put_choices(element, true, picked), do: Map.put(element, :initial_options, picked)

  defp put_choices(element, false, [picked | _rest]),
    do: Map.put(element, :initial_option, picked)

  defp choose_date(%{"enableDate" => true, "enableTime" => true}), do: "datetime"
  defp choose_date(%{"enableTime" => true}), do: "time"
  defp choose_date(_component), do: "date"

  defp date_element("date", value),
    do: put_initial(%{type: "datepicker"}, :initial_date, date_part(value))

  defp date_element("time", value),
    do: put_initial(%{type: "timepicker"}, :initial_time, time_part(value))

  defp date_element("datetime", value),
    do: put_initial(%{type: "datetimepicker"}, :initial_date_time, unix_time(value))

  defp date_part(value) do
    sliced = String.slice(value, 0, 10)

    case Date.from_iso8601(sliced) do
      {:ok, date} -> Date.to_iso8601(date)
      {:error, _why} -> nil
    end
  end

  defp time_part(value) do
    case Regex.run(~r/\d{2}:\d{2}/, value) do
      [time] -> time
      nil -> nil
    end
  end

  defp unix_time(value) do
    case NaiveDateTime.from_iso8601(value) do
      {:ok, time} ->
        time
        |> DateTime.from_naive!("Etc/UTC")
        |> DateTime.to_unix()

      {:error, _why} ->
        nil
    end
  end

  defp number_input(element, "number") do
    %{type: "number_input", is_decimal_allowed: true}
    |> put_initial(:initial_value, element[:initial_value])
    |> put_initial(:placeholder, element[:placeholder])
  end

  defp number_input(element, "text"), do: element

  defp put_initial(element, _key, nil), do: element
  defp put_initial(element, _key, ""), do: element
  defp put_initial(element, key, value), do: Map.put(element, key, value)

  defp put_placeholder(element, ""), do: element
  defp put_placeholder(element, text), do: Map.put(element, :placeholder, plain(text, 150))

  defp plain(text, max) do
    text
    |> Blocks.clip(max)
    |> Blocks.plain()
  end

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

  defp join_buttons(pieces) do
    pieces
    |> Enum.chunk_by(&elem(&1, 0))
    |> Enum.flat_map(&join_run/1)
  end

  defp join_run([{:button, _button} | _rest] = run) do
    run
    |> Enum.map(&elem(&1, 1))
    |> Enum.chunk_every(@max_buttons)
    |> Enum.map(&%{type: "actions", elements: &1})
  end

  defp join_run(blocks), do: Enum.map(blocks, &elem(&1, 1))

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
      _none -> []
    end
  end

  defp locate_binding(scope, %{"@path" => path}), do: Scope.locate(scope, path)
  defp locate_binding(_scope, _value), do: nil

  defp fill("", fallback), do: fallback
  defp fill(text, _fallback), do: text
end
