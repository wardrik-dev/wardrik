defmodule WardrikWeb.Catalog do
  @moduledoc """
  Draws the components of A2UI's basic catalog and of Wardrik's catalog, for
  `WardrikWeb.Surface`. `WardrikWeb.Chart` draws `Chart`.

  Each element's ID joins the surface's ID, the component's ID and, in a template, the item's
  index, so the same component keeps the same element from one render to the next. Inputs write to
  the data path that their `value` binds, through the surface's form. An input whose `value` binds
  no path is read-only.

  Links, images, videos and audio load only `http` and `https` URLs. `Icon` draws each of the
  catalog's icon names with its Material Symbols shape, and draws an `svgPath` in a 24 by 24 view
  box.
  """

  use Phoenix.Component

  alias WardrikA2UI.Conversion
  alias WardrikA2UI.Expression
  alias WardrikA2UI.KeyValue
  alias WardrikA2UI.Scope
  alias WardrikA2UI.Series
  alias WardrikA2UI.Surface
  alias WardrikA2UI.Table
  alias WardrikWeb.Timeline

  defmodule UI do
    @moduledoc """
    What every component of a surface draws with: the surface's element ID, the LiveComponent
    that takes the surface's events, the tabs and dialogs that are open by element ID, what the
    person typed into each filterable picker's search by element ID, and the data paths that the
    person changed.
    """

    @enforce_keys [:prefix, :target, :open, :filters, :touched]
    defstruct @enforce_keys

    @type t :: %__MODULE__{
            prefix: String.t(),
            target: %Phoenix.LiveComponent.CID{},
            open: %{String.t() => non_neg_integer()},
            filters: %{String.t() => String.t()},
            touched: MapSet.t(String.t())
          }
  end

  @icons_file Path.join([__DIR__, "..", "..", "priv", "icons", "material_symbols.json"])
  @external_resource @icons_file
  @icons @icons_file
         |> File.read!()
         |> JSON.decode!()

  @doc """
  Draws the component `id` of the scope's surface, or a placeholder until the component arrives.

  `inline` draws text without paragraphs, for inside a button.
  """
  attr :id, :string, required: true
  attr :scope, Scope, required: true
  attr :ui, UI, required: true
  attr :inline, :boolean, default: false

  @spec component(map()) :: Phoenix.LiveView.Rendered.t()
  def component(assigns) do
    %{scope: scope, ui: ui, id: id} = assigns
    assigns = assign(assigns, :dom, name_element(ui, id, scope))

    case Surface.fetch_component(scope.surface, id) do
      {:ok, component} ->
        accessible = Map.get(component, "@accessibility", %{})

        assigns
        |> assign(:component, component)
        |> assign(:style, style_weight(component))
        |> assign(:label, read_text(scope, accessible["label"]))
        |> draw()

      :error ->
        ~H"""
        <div class="a2ui-wait" id={@dom} aria-hidden="true"></div>
        """
    end
  end

  defp draw(%{component: %{"component" => "Text"}, inline: true} = assigns) do
    ~H"""
    <span id={@dom} class="a2ui-text" style={@style}>{read_text(@scope, @component["text"])}</span>
    """
  end

  defp draw(%{component: %{"component" => "Text"}} = assigns) do
    ~H"""
    <div id={@dom} class={["a2ui-text", @component["variant"] == "caption" && "sub"]} style={@style}>
      <Timeline.markdown text={read_text(@scope, @component["text"])} />
    </div>
    """
  end

  defp draw(%{component: %{"component" => "Image"}} = assigns) do
    assigns = assign(assigns, :url, read_url(assigns.scope, assigns.component["url"]))

    ~H"""
    <img
      :if={@url}
      id={@dom}
      class="a2ui-image"
      src={@url}
      alt={read_text(@scope, @component["description"])}
      loading="lazy"
      data-variant={@component["variant"]}
      data-fit={@component["fit"]}
      style={@style}
    />
    """
  end

  defp draw(%{component: %{"component" => "Icon"}} = assigns) do
    assigns = assign(assigns, :icon, read_icon(assigns.scope, assigns.component["name"]))

    ~H"""
    <span id={@dom} class="a2ui-icon" role="img" aria-label={@label || @icon.name} style={@style}>
      <svg :if={@icon.path} viewBox={@icon.box} aria-hidden="true">
        <path d={@icon.path} />
      </svg>
    </span>
    """
  end

  defp draw(%{component: %{"component" => "Video"}} = assigns) do
    assigns = assign(assigns, :url, read_url(assigns.scope, assigns.component["url"]))

    ~H"""
    <video
      :if={@url}
      id={@dom}
      class="a2ui-media"
      src={@url}
      poster={read_url(@scope, @component["posterUrl"])}
      controls
      preload="metadata"
      aria-label={@label}
      style={@style}
    ></video>
    """
  end

  defp draw(%{component: %{"component" => "AudioPlayer"}} = assigns) do
    assigns = assign(assigns, :url, read_url(assigns.scope, assigns.component["url"]))

    ~H"""
    <figure :if={@url} id={@dom} class="a2ui-audio" style={@style}>
      <audio src={@url} controls preload="metadata" aria-label={@label}></audio>
      <figcaption :if={@component["description"]} class="sub">
        {read_text(@scope, @component["description"])}
      </figcaption>
    </figure>
    """
  end

  defp draw(%{component: %{"component" => kind}} = assigns) when kind in ~w(Row Column List) do
    ~H"""
    <div
      id={@dom}
      class="a2ui-flex"
      data-kind={@component["component"]}
      data-direction={@component["direction"]}
      data-justify={@component["justify"]}
      data-align={@component["align"]}
      aria-label={@label}
      style={@style}
    >
      <.children scope={@scope} refs={@component["children"]} ui={@ui} />
    </div>
    """
  end

  defp draw(%{component: %{"component" => "Card"}} = assigns) do
    ~H"""
    <div id={@dom} class="a2ui-card" aria-label={@label} style={@style}>
      <.children scope={@scope} refs={@component["child"]} ui={@ui} />
    </div>
    """
  end

  defp draw(%{component: %{"component" => "Tabs"}} = assigns) do
    assigns = assign(assigns, :open, Map.get(assigns.ui.open, assigns.dom, 0))

    ~H"""
    <div id={@dom} class="a2ui-tabs" style={@style}>
      <div class="a2ui-tablist" role="tablist" aria-label={@label}>
        <button
          :for={{tab, index} <- Enum.with_index(@component["tabs"])}
          :key={index}
          id={"#{@dom}-tab-#{index}"}
          type="button"
          role="tab"
          class={["a2ui-tab", index == @open && "on"]}
          aria-selected={to_string(index == @open)}
          phx-click="open"
          phx-value-place={@dom}
          phx-value-index={index}
          phx-target={@ui.target}
        >{read_text(@scope, tab["title"])}</button>
      </div>
      <div
        :for={{tab, index} <- Enum.with_index(@component["tabs"])}
        :key={index}
        id={"#{@dom}-panel-#{index}"}
        role="tabpanel"
        hidden={index != @open}
      >
        <.children scope={@scope} refs={tab["child"]} ui={@ui} />
      </div>
    </div>
    """
  end

  defp draw(%{component: %{"component" => "Modal"}} = assigns) do
    assigns = assign(assigns, :open, Map.get(assigns.ui.open, assigns.dom, 0) == 1)

    ~H"""
    <div id={@dom} class="a2ui-modal" style={@style}>
      <div
        class="a2ui-trigger"
        phx-click="open"
        phx-value-place={@dom}
        phx-value-index="1"
        phx-target={@ui.target}
      >
        <.children scope={@scope} refs={@component["trigger"]} ui={@ui} />
      </div>
      <div class="a2ui-backdrop" hidden={!@open}>
        <div class="a2ui-dialog" role="dialog" aria-modal="true" aria-label={@label}>
          <button
            type="button"
            class="btn borderless a2ui-close"
            aria-label="Close"
            phx-click="open"
            phx-value-place={@dom}
            phx-value-index="0"
            phx-target={@ui.target}
          >✕</button>
          <.children scope={@scope} refs={@component["content"]} ui={@ui} />
        </div>
      </div>
    </div>
    """
  end

  defp draw(%{component: %{"component" => "Chart"}} = assigns) do
    %{scope: scope, component: component} = assigns

    assigns =
      assigns
      |> assign(:title, read_text(scope, component["title"]))
      |> assign(:series, Series.read(scope, component))

    ~H"""
    <WardrikWeb.Chart.chart
      id={@dom}
      title={@title}
      variant={Map.get(@component, "variant", "line")}
      unit={@component["unit"]}
      series={@series}
      label={@label}
      style={@style}
    />
    """
  end

  defp draw(%{component: %{"component" => "Table"}} = assigns) do
    assigns = assign(assigns, :table, Table.read(assigns.scope, assigns.component))

    ~H"""
    <figure id={@dom} class="a2ui-table" style={@style} aria-label={@label}>
      <figcaption :if={@table.title != ""} class="a2ui-chart-title">{@table.title}</figcaption>
      <div class="a2ui-table-scroll">
        <table class="list">
          <thead>
            <tr>
              <th :for={column <- @table.columns} class={column.align == :end && "num"}>
                {column.label}
              </th>
            </tr>
          </thead>
          <tbody>
            <tr :for={row <- @table.rows}>
              <td
                :for={{cell, column} <- Enum.zip(row, @table.columns)}
                class={column.align == :end && "num"}
              >
                {cell}
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </figure>
    """
  end

  defp draw(%{component: %{"component" => "KeyValue"}} = assigns) do
    assigns = assign(assigns, :values, KeyValue.read(assigns.scope, assigns.component))

    ~H"""
    <figure id={@dom} class="a2ui-table" style={@style} aria-label={@label}>
      <figcaption :if={@values.title != ""} class="a2ui-chart-title">{@values.title}</figcaption>
      <dl class="a2ui-keyvalue">
        <div :for={{label, value} <- @values.items} class="a2ui-keyvalue-item">
          <dt>{label}</dt>
          <dd>{value}</dd>
        </div>
      </dl>
    </figure>
    """
  end

  defp draw(%{component: %{"component" => "Divider"}} = assigns) do
    ~H"""
    <hr id={@dom} class="a2ui-divider" data-axis={@component["axis"]} />
    """
  end

  defp draw(%{component: %{"component" => "Button"}} = assigns) do
    %{scope: scope, component: component} = assigns
    checks = Map.get(component, "@checks", [])

    assigns
    |> assign(:link, read_link(scope, component["action"]))
    |> assign(:event, Map.has_key?(component["action"], "event"))
    |> assign(:failing, Expression.check(scope, checks))
    |> draw_button()
  end

  defp draw(%{component: %{"component" => "TextField"}} = assigns) do
    %{scope: scope, component: component} = assigns

    assigns
    |> assign(:path, locate_binding(scope, component["value"]))
    |> assign(:value, read_text(scope, component["value"]))
    |> assign(:variant, Map.get(component, "variant", "shortText"))
    |> draw_text_field()
  end

  defp draw(%{component: %{"component" => "CheckBox"}} = assigns) do
    %{scope: scope, component: component} = assigns
    checked = Expression.read(scope, component["value"])

    assigns =
      assigns
      |> assign(:path, locate_binding(scope, component["value"]))
      |> assign(:checked, Conversion.to_boolean(checked))

    ~H"""
    <label id={@dom} class="a2ui-check" style={@style}>
      <input type="hidden" name={name_field("flag", @path)} value="false" disabled={!@path} />
      <input
        type="checkbox"
        name={name_field("flag", @path)}
        value="true"
        checked={@checked}
        disabled={!@path}
        aria-label={@label}
      />
      <span>{read_text(@scope, @component["label"])}</span>
    </label>
    """
  end

  defp draw(%{component: %{"component" => "ChoicePicker"}} = assigns) do
    %{scope: scope, component: component} = assigns

    assigns =
      assigns
      |> assign(:path, locate_binding(scope, component["value"]))
      |> assign(:chosen, read_choices(scope, component["value"]))
      |> assign(:multiple, component["variant"] == "multipleSelection")
      |> assign(:filter, Map.get(assigns.ui.filters, assigns.dom, ""))
      |> assign(:options, label_options(scope, component["options"]))

    assigns = assign(assigns, :shown, filter_options(assigns.options, assigns.filter))

    ~H"""
    <fieldset id={@dom} class="a2ui-choices" data-style={@component["displayStyle"]} style={@style}>
      <legend :if={@component["label"]}>{read_text(@scope, @component["label"])}</legend>
      <input
        :if={@component["filterable"]}
        type="search"
        class="a2ui-filter"
        name={"filter[#{@dom}]"}
        value={@filter}
        placeholder="Filter"
        aria-label={"Filter #{read_text(@scope, @component["label"]) || "options"}"}
        phx-debounce="150"
      />
      <input
        :if={@multiple}
        type="hidden"
        name={name_field("choice", @path) <> "[]"}
        value=""
        disabled={!@path}
      />
      <label
        :for={{value, label} <- @options}
        :key={value}
        class="a2ui-choice"
        hidden={value not in @shown}
      >
        <input
          type={if @multiple, do: "checkbox", else: "radio"}
          name={name_field("choice", @path) <> "[]"}
          value={value}
          checked={value in @chosen}
          disabled={!@path}
        />
        <span>{label}</span>
      </label>
      <p :if={@shown == []} class="sub">No options match.</p>
    </fieldset>
    """
  end

  defp draw(%{component: %{"component" => "Slider"}} = assigns) do
    %{scope: scope, component: component} = assigns
    min = Map.get(component, "min", 0)
    value = Expression.read(scope, component["value"])

    assigns =
      assigns
      |> assign(:path, locate_binding(scope, component["value"]))
      |> assign(:min, min)
      |> assign(:step, choose_step(min, component["max"], component["steps"]))
      |> assign(:value, Conversion.to_number(value))

    ~H"""
    <label id={@dom} class="a2ui-field a2ui-slider" style={@style}>
      <span :if={@component["label"]}>{read_text(@scope, @component["label"])}</span>
      <span class="a2ui-range">
        <input
          type="range"
          name={name_field("number", @path)}
          min={@min}
          max={@component["max"]}
          step={@step}
          value={@value}
          disabled={!@path}
          aria-label={@label}
          phx-debounce="100"
        />
        <output>{@value}</output>
      </span>
    </label>
    """
  end

  defp draw(%{component: %{"component" => "DateTimeInput"}} = assigns) do
    %{scope: scope, component: component} = assigns

    assigns =
      assigns
      |> assign(:path, locate_binding(scope, component["value"]))
      |> assign(:type, choose_date_type(component))

    ~H"""
    <label id={@dom} class="a2ui-field" style={@style}>
      <span :if={@component["label"]}>{read_text(@scope, @component["label"])}</span>
      <input
        type={@type}
        name={name_field("text", @path)}
        value={read_text(@scope, @component["value"])}
        min={read_text(@scope, @component["min"])}
        max={read_text(@scope, @component["max"])}
        readonly={!@path}
        aria-label={@label}
        phx-debounce="300"
      />
    </label>
    """
  end

  defp draw_button(%{link: link} = assigns) when is_binary(link) do
    ~H"""
    <a
      id={@dom}
      class={["btn", variant_class(@component["variant"])]}
      href={@link}
      target="_blank"
      rel="noopener noreferrer"
      aria-label={@label}
      style={@style}
    >
      <.children scope={@scope} refs={@component["child"]} ui={@ui} inline={true} />
    </a>
    """
  end

  defp draw_button(assigns) do
    ~H"""
    <button
      id={@dom}
      type="button"
      class={["btn", variant_class(@component["variant"])]}
      disabled={!@event or @failing != []}
      title={Enum.map_join(@failing, " ", & &1["message"])}
      aria-label={@label}
      style={@style}
      phx-click="act"
      phx-value-component={@id}
      phx-value-path={@scope.path}
      phx-value-indexes={Enum.join(@scope.indexes, ",")}
      phx-target={@ui.target}
    >
      <.children scope={@scope} refs={@component["child"]} ui={@ui} inline={true} />
    </button>
    """
  end

  defp draw_text_field(assigns) do
    checks = Map.get(assigns.component, "@checks", [])

    assigns =
      assign(assigns, :failing, list_failures(assigns.scope, assigns.ui, assigns.path, checks))

    ~H"""
    <label id={@dom} class="a2ui-field" style={@style}>
      <span>{read_text(@scope, @component["label"])}</span>
      <textarea
        :if={@variant == "longText"}
        name={name_field("text", @path)}
        placeholder={read_text(@scope, @component["placeholder"])}
        readonly={!@path}
        aria-label={@label}
        aria-invalid={to_string(@failing != [])}
        phx-debounce="300"
      >{@value}</textarea>
      <input
        :if={@variant != "longText"}
        type={input_type(@variant)}
        name={name_field(group_field(@variant), @path)}
        value={@value}
        placeholder={read_text(@scope, @component["placeholder"])}
        readonly={!@path}
        autocomplete={if @variant == "obscured", do: "off"}
        aria-label={@label}
        aria-invalid={to_string(@failing != [])}
        phx-debounce="300"
      />
      <span :for={failure <- @failing} class="a2ui-problem">{failure["message"]}</span>
    </label>
    """
  end

  attr :scope, Scope, required: true
  attr :refs, :any, required: true
  attr :ui, UI, required: true
  attr :inline, :boolean, default: false

  defp children(assigns) do
    ~H"""
    <.component
      :for={{id, scope} <- Surface.children(@scope, @refs)}
      :key={name_element(@ui, id, scope)}
      id={id}
      scope={scope}
      ui={@ui}
      inline={@inline}
    />
    """
  end

  defp name_element(ui, id, scope) do
    indexes = Enum.reverse(scope.indexes)
    Enum.join([ui.prefix, id | indexes], "-")
  end

  defp name_field(_group, nil), do: nil
  defp name_field(group, path), do: "#{group}[#{path}]"

  defp group_field("number"), do: "number"
  defp group_field(_variant), do: "text"

  defp input_type("number"), do: "number"
  defp input_type("obscured"), do: "password"
  defp input_type(_variant), do: "text"

  defp variant_class("primary"), do: "primary"
  defp variant_class("borderless"), do: "borderless"
  defp variant_class(_variant), do: nil

  defp style_weight(%{"weight" => weight}) when is_number(weight), do: "flex: #{weight} 1 0"
  defp style_weight(_component), do: nil

  defp read_text(_scope, nil), do: nil

  defp read_text(scope, value) do
    scope
    |> Expression.read(value)
    |> Conversion.to_text()
  end

  defp read_icon(scope, %{"svgPath" => path}) do
    %{name: nil, box: "0 0 24 24", path: read_text(scope, path)}
  end

  defp read_icon(scope, name) do
    text = read_text(scope, name)
    %{name: text, box: "0 -960 960 960", path: Map.get(@icons, text)}
  end

  defp read_url(scope, value) do
    url = read_text(scope, value)
    if is_binary(url) and String.match?(url, ~r{\Ahttps?://}i), do: url
  end

  defp read_link(scope, %{"functionCall" => %{"@call" => "openUrl", "args" => %{"url" => url}}}),
    do: read_url(scope, url)

  defp read_link(_scope, _action), do: nil

  defp label_options(scope, options),
    do: for(option <- options, do: {option["value"], read_text(scope, option["label"]) || ""})

  defp filter_options(options, ""), do: Enum.map(options, &elem(&1, 0))

  defp filter_options(options, filter) do
    wanted = String.downcase(filter)

    options
    |> Enum.filter(fn {_value, label} -> match_label?(label, wanted) end)
    |> Enum.map(&elem(&1, 0))
  end

  defp match_label?(label, wanted) do
    label
    |> String.downcase()
    |> String.contains?(wanted)
  end

  defp read_choices(scope, value) do
    case Expression.read(scope, value) do
      chosen when is_list(chosen) -> Enum.map(chosen, &Conversion.to_text/1)
      _none -> []
    end
  end

  defp locate_binding(scope, %{"@path" => path}), do: Scope.locate(scope, path)
  defp locate_binding(_scope, _value), do: nil

  defp list_failures(scope, ui, path, checks) do
    if MapSet.member?(ui.touched, path), do: Expression.check(scope, checks), else: []
  end

  defp choose_step(_min, _max, nil), do: "any"
  defp choose_step(min, max, steps), do: (max - min) / steps

  defp choose_date_type(%{"enableDate" => true, "enableTime" => true}), do: "datetime-local"
  defp choose_date_type(%{"enableTime" => true}), do: "time"
  defp choose_date_type(_component), do: "date"
end
