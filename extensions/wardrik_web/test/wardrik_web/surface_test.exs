defmodule WardrikWeb.SurfaceTest do
  use ExUnit.Case, async: true

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint WardrikWeb.Test.Endpoint
  @basic "https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json"
  @wardrik "https://wardrik.tech/a2ui/v1/catalog.json"

  defmodule Host do
    use Phoenix.LiveView

    @impl true
    def mount(_params, %{"messages" => messages}, socket),
      do: {:ok, assign(socket, messages: messages, sent: [], renders: 0)}

    @impl true
    def render(assigns) do
      ~H"""
      <.live_component module={WardrikWeb.Surface} id="s" messages={@messages} />
      <pre id="sent">{JSON.encode!(@sent)}</pre>
      <span id="renders">{@renders}</span>
      """
    end

    @impl true
    def handle_info({:add, more}, socket),
      do: {:noreply, update(socket, :messages, &(&1 ++ more))}

    def handle_info(:render, socket), do: {:noreply, update(socket, :renders, &(&1 + 1))}

    def handle_info({WardrikWeb.Surface, message, data}, socket),
      do: {:noreply, update(socket, :sent, &[%{"message" => message, "data" => data} | &1])}
  end

  defp open(messages) do
    {:ok, view, _html} = live_isolated(build_conn(), Host, session: %{"messages" => messages})
    view
  end

  defp create(data \\ %{}),
    do: %{
      "version" => "1.0",
      "createSurface" => %{"surfaceId" => "form", "catalogId" => @basic, "dataModel" => data}
    }

  defp components(list),
    do: %{
      "version" => "1.0",
      "updateComponents" => %{"surfaceId" => "form", "components" => list}
    }

  defp read_sent(view) do
    view
    |> element("#sent")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> JSON.decode!()
  end

  @form [
    %{"id" => "root", "component" => "Card", "child" => "body"},
    %{"id" => "body", "component" => "Column", "children" => ["greeting", "name", "send"]},
    %{
      "id" => "greeting",
      "component" => "Text",
      "text" => %{"@call" => "formatString", "args" => %{"value" => "Hello, ${/form/name}"}}
    },
    %{
      "id" => "name",
      "component" => "TextField",
      "label" => "Name",
      "value" => %{"@path" => "/form/name"},
      "@checks" => [
        %{
          "condition" => %{
            "@call" => "required",
            "args" => %{"value" => %{"@path" => "/form/name"}}
          }
        }
      ]
    },
    %{
      "id" => "send",
      "component" => "Button",
      "variant" => "primary",
      "child" => "sendLabel",
      "action" => %{
        "event" => %{
          "name" => "greet",
          "userMessage" => %{
            "@call" => "formatString",
            "args" => %{"value" => "Greet ${/form/name}"}
          },
          "context" => %{"name" => %{"@path" => "/form/name"}}
        }
      },
      "@checks" => [
        %{
          "condition" => %{
            "@call" => "required",
            "args" => %{"value" => %{"@path" => "/form/name"}}
          }
        }
      ]
    },
    %{"id" => "sendLabel", "component" => "Text", "text" => "Send"}
  ]

  test "draws a surface as its messages stream in, holding the place of what hasn't arrived" do
    [root, body | rest] = @form
    view = open([create(), components([root, body])])

    assert has_element?(view, "#s-root.a2ui-card #s-body.a2ui-flex")
    assert has_element?(view, "#s-greeting.a2ui-wait")

    send(view.pid, {:add, [components(rest)]})

    assert has_element?(view, "#s-greeting.a2ui-text", "Hello,")
    assert has_element?(view, ~s(#s-name input[name="text[/form/name]"]))
    assert has_element?(view, "#s-send.btn.primary[disabled]", "Send")
  end

  test "keeps what a person enters while the page renders again, and sends the click" do
    view = open([create(), components(@form)])

    view
    |> element("#s-form")
    |> render_change(%{"_target" => ["text", "/form/name"], "text" => %{"/form/name" => "Ana"}})

    send(view.pid, :render)

    send(
      view.pid,
      {:add, [components([%{"id" => "sendLabel", "component" => "Text", "text" => "Go"}])]}
    )

    assert has_element?(view, "#s-greeting", "Hello, Ana")
    assert has_element?(view, ~s(#s-name input[value="Ana"]))
    assert has_element?(view, "#s-send:not([disabled])", "Go")

    view
    |> element("#s-send")
    |> render_click()

    assert [
             %{
               "message" => %{
                 "version" => "1.0",
                 "action" => %{
                   "name" => "greet",
                   "surfaceId" => "form",
                   "sourceComponentId" => "send",
                   "userMessage" => "Greet Ana",
                   "context" => %{"name" => "Ana"}
                 }
               },
               "data" => nil
             }
           ] = read_sent(view)
  end

  test "sends the data model with a click when the surface asks for it" do
    create =
      put_in(create(%{"form" => %{"plan" => "blue"}}), ["createSurface", "sendDataModel"], true)

    view = open([create, components(@form)])

    view
    |> element("#s-form")
    |> render_change(%{"_target" => ["text", "/form/name"], "text" => %{"/form/name" => "Ana"}})

    view
    |> element("#s-send")
    |> render_click()

    assert [%{"data" => %{"form" => %{"name" => "Ana", "plan" => "blue"}}}] = read_sent(view)
  end

  test "shows a check's message only once the person has changed the field" do
    view = open([create(), components(@form)])

    refute has_element?(view, "#s-name .a2ui-problem")

    view
    |> element("#s-form")
    |> render_change(%{"_target" => ["text", "/form/name"], "text" => %{"/form/name" => ""}})

    assert has_element?(view, "#s-name .a2ui-problem", "This field is required.")
  end

  test "repeats a template for each item, with an element for each" do
    list = [
      %{
        "id" => "root",
        "component" => "List",
        "children" => %{"componentId" => "row", "path" => "/people"}
      },
      %{
        "id" => "row",
        "component" => "CheckBox",
        "label" => %{"@path" => "name"},
        "value" => %{"@path" => "on"}
      }
    ]

    view =
      open([
        create(%{"people" => [%{"name" => "Ana", "on" => true}, %{"name" => "Bo"}]}),
        components(list)
      ])

    assert has_element?(
             view,
             ~s(#s-row-0 input[type=checkbox][name="flag[/people/0/on]"][checked])
           )

    assert has_element?(view, "#s-row-1", "Bo")
    refute has_element?(view, "#s-row-1 input[checked]")

    view
    |> element("#s-form")
    |> render_change(%{
      "_target" => ["flag", "/people/1/on"],
      "flag" => %{"/people/1/on" => "true"}
    })

    assert has_element?(view, "#s-row-1 input[type=checkbox][checked]")
  end

  test "keeps the open tab and dialog, and every tab's inputs, in place" do
    layout = [
      %{
        "id" => "root",
        "component" => "Tabs",
        "tabs" => [
          %{"title" => "One", "child" => "first"},
          %{"title" => "Two", "child" => "dialog"}
        ]
      },
      %{
        "id" => "first",
        "component" => "TextField",
        "label" => "First",
        "value" => %{"@path" => "/a"}
      },
      %{"id" => "dialog", "component" => "Modal", "trigger" => "open", "content" => "inside"},
      %{"id" => "open", "component" => "Text", "text" => "Open"},
      %{"id" => "inside", "component" => "Text", "text" => "Inside"}
    ]

    view = open([create(), components(layout)])

    assert has_element?(view, "#s-root-panel-1[hidden]")

    view
    |> element("#s-root-tab-1")
    |> render_click()

    assert has_element?(view, "#s-root-panel-0[hidden] #s-first input")
    assert has_element?(view, "#s-root-tab-1.on")
    assert has_element?(view, "#s-dialog .a2ui-backdrop[hidden]")

    view
    |> element("#s-dialog .a2ui-trigger")
    |> render_click()

    assert has_element?(view, "#s-dialog .a2ui-backdrop:not([hidden])", "Inside")

    view
    |> element("#s-dialog .a2ui-close")
    |> render_click()

    assert has_element?(view, "#s-dialog .a2ui-backdrop[hidden]")
  end

  test "links only to web addresses" do
    layout = [
      %{"id" => "root", "component" => "Row", "children" => ["web", "script", "picture"]},
      link_button("web", "https://example.test/docs"),
      link_button("script", "javascript:alert(1)"),
      %{"id" => "picture", "component" => "Image", "url" => "file:///etc/passwd"},
      %{"id" => "webLabel", "component" => "Text", "text" => "Docs"},
      %{"id" => "scriptLabel", "component" => "Text", "text" => "Script"}
    ]

    view = open([create(), components(layout)])

    assert has_element?(
             view,
             ~s(a#s-web[href="https://example.test/docs"][target=_blank]),
             "Docs"
           )

    assert has_element?(view, "button#s-script[disabled]", "Script")
    refute has_element?(view, "#s-picture")
  end

  test "says when part of an answer can't be shown, and keeps the rest" do
    view = open([create(), components(@form)])

    send(view.pid, {:add, [components([%{"id" => "root", "component" => "Chart"}])]})

    assert has_element?(view, "#s .sub", "Part of this answer can't be shown.")
    assert has_element?(view, "#s-root.a2ui-card")
  end

  test "draws pickers, sliders and dates bound to the data model" do
    layout = [
      %{"id" => "root", "component" => "Column", "children" => ["pick", "level", "day"]},
      %{
        "id" => "pick",
        "component" => "ChoicePicker",
        "label" => "Colors",
        "variant" => "multipleSelection",
        "displayStyle" => "chips",
        "options" => [
          %{"label" => "Red", "value" => "red"},
          %{"label" => "Blue", "value" => "blue"}
        ],
        "value" => %{"@path" => "/colors"}
      },
      %{
        "id" => "level",
        "component" => "Slider",
        "label" => "Level",
        "max" => 10,
        "steps" => 5,
        "value" => %{"@path" => "/level"}
      },
      %{
        "id" => "day",
        "component" => "DateTimeInput",
        "label" => "Day",
        "enableDate" => true,
        "value" => %{"@path" => "/day"}
      }
    ]

    view =
      open([
        create(%{"colors" => ["blue"], "level" => 4, "day" => "2026-12-20"}),
        components(layout)
      ])

    assert has_element?(view, ~s(#s-pick input[type=checkbox][value=blue][checked]))
    assert has_element?(view, ~s(#s-level input[type=range][step="2.0"][value="4"]))
    assert has_element?(view, ~s(#s-day input[type=date][value="2026-12-20"]))

    view
    |> element("#s-form")
    |> render_change(%{
      "_target" => ["choice", "/colors"],
      "choice" => %{"/colors" => ["", "red"]}
    })

    view
    |> element("#s-form")
    |> render_change(%{"_target" => ["number", "/level"], "number" => %{"/level" => "8"}})

    assert has_element?(view, ~s(#s-pick input[value=red][checked]))
    refute has_element?(view, ~s(#s-pick input[value=blue][checked]))
    assert has_element?(view, "#s-level output", "8")
  end

  test "takes one option unless the picker allows several, and filters its options by label" do
    layout = [
      %{
        "id" => "root",
        "component" => "ChoicePicker",
        "label" => "Region",
        "filterable" => true,
        "options" => [
          %{"label" => "US East", "value" => "use"},
          %{"label" => "US West", "value" => "usw"},
          %{"label" => "Europe", "value" => "eu"}
        ],
        "value" => %{"@path" => "/region"}
      }
    ]

    view = open([create(%{"region" => ["eu"]}), components(layout)])

    assert has_element?(view, ~s(#s-root input[type=radio][value=eu][checked]))
    assert has_element?(view, ~s(#s-root input[type=search][name="filter[s-root]"]))

    view
    |> element("#s-form")
    |> render_change(%{"_target" => ["filter", "s-root"], "filter" => %{"s-root" => "us "}})

    assert has_element?(view, ~s|#s-root label:not([hidden]) input[value=use]|)
    assert has_element?(view, ~s|#s-root label:not([hidden]) input[value=usw]|)
    assert has_element?(view, ~s(#s-root label[hidden] input[value=eu][checked]))
    assert has_element?(view, ~s(#s-root input[type=search][value="us "]))

    view
    |> element("#s-form")
    |> render_change(%{"_target" => ["filter", "s-root"], "filter" => %{"s-root" => "asia"}})

    assert has_element?(view, "#s-root .sub", "No options match.")
  end

  test "draws media, icons, dividers and each kind of text field" do
    layout = [
      %{
        "id" => "root",
        "component" => "Column",
        "children" => [
          "clip",
          "sound",
          "star",
          "mark",
          "line",
          "note",
          "count",
          "secret",
          "fixed"
        ]
      },
      %{"id" => "clip", "component" => "Video", "url" => "https://example.test/a.mp4"},
      %{
        "id" => "sound",
        "component" => "AudioPlayer",
        "url" => "https://example.test/a.mp3",
        "description" => "The intro"
      },
      %{"id" => "star", "component" => "Icon", "name" => "star", "weight" => 1},
      %{"id" => "mark", "component" => "Icon", "name" => %{"svgPath" => "M2 2h20v20H2z"}},
      %{"id" => "line", "component" => "Divider", "axis" => "vertical"},
      %{
        "id" => "note",
        "component" => "TextField",
        "label" => "Note",
        "variant" => "longText",
        "value" => %{"@path" => "/note"}
      },
      %{
        "id" => "count",
        "component" => "TextField",
        "label" => "Count",
        "variant" => "number",
        "value" => %{"@path" => "/count"}
      },
      %{
        "id" => "secret",
        "component" => "TextField",
        "label" => "Key",
        "variant" => "obscured",
        "value" => %{"@path" => "/key"}
      },
      %{"id" => "fixed", "component" => "TextField", "label" => "Plan", "value" => "Pro"}
    ]

    view = open([create(%{"note" => "Hi"}), components(layout)])

    assert has_element?(view, ~s(video#s-clip[src="https://example.test/a.mp4"][controls]))
    assert has_element?(view, ~s(#s-sound audio[src="https://example.test/a.mp3"]))
    assert has_element?(view, "#s-sound figcaption", "The intro")
    assert has_element?(view, ~s(#s-star[role=img][aria-label=star][style="flex: 1 1 0"]))
    assert has_element?(view, ~s(#s-star svg[viewBox="0 -960 960 960"] path[d^="m233-120"]))
    assert has_element?(view, ~s(#s-mark svg[viewBox="0 0 24 24"] path[d="M2 2h20v20H2z"]))
    assert has_element?(view, ~s(hr#s-line[data-axis=vertical]))
    assert has_element?(view, ~s(#s-note textarea[name="text[/note]"]), "Hi")
    assert has_element?(view, ~s(#s-count input[type=number][name="number[/count]"]))
    assert has_element?(view, ~s(#s-secret input[type=password][autocomplete=off]))
    assert has_element?(view, ~s(#s-fixed input[readonly][value=Pro]))
    refute has_element?(view, "#s-fixed input[name]")

    view
    |> element("#s-form")
    |> render_change(%{"_target" => ["number", "/count"], "number" => %{"/count" => "3"}})

    assert has_element?(view, ~s(#s-count input[value="3"]))
  end

  test "draws a chart as its points stream in, keeping each series' color" do
    points = fn values ->
      values
      |> Enum.with_index()
      |> Enum.map(fn {v, n} -> %{"t" => "2026-12-#{10 + n}", "v" => v} end)
    end

    create = %{
      "version" => "1.0",
      "createSurface" => %{
        "surfaceId" => "form",
        "catalogId" => @wardrik,
        "dataModel" => %{"p50" => [], "p95" => []}
      }
    }

    chart = %{
      "id" => "latency",
      "component" => "Chart",
      "title" => "Latency",
      "unit" => "ms",
      "series" => [
        %{"label" => "p50", "points" => %{"@path" => "/p50"}},
        %{"label" => "p95", "points" => %{"@path" => "/p95"}}
      ]
    }

    view =
      open([
        create,
        components([%{"id" => "root", "component" => "Card", "child" => "latency"}, chart])
      ])

    assert has_element?(view, "#s-latency figcaption", "Latency")
    assert has_element?(view, "#s-latency svg[role=img][aria-label=Latency]")
    assert has_element?(view, "#s-latency .a2ui-none", "No data yet.")
    refute has_element?(view, "#s-latency details")
    assert has_element?(view, "#s-latency .a2ui-legend .s1", "p95")

    update = %{
      "version" => "1.0",
      "updateDataModel" => %{
        "surfaceId" => "form",
        "path" => "/p95",
        "value" => points.([200, 260, 240])
      }
    }

    send(view.pid, {:add, [update]})

    assert has_element?(view, "#s-latency g.s1 path.line[d^=M]")

    assert has_element?(view, "#s-latency rect.band title", "Dec 10, 2026 00:00: p95 200 ms")

    assert has_element?(view, "#s-latency g.s0 path.line:not([d])")
    assert has_element?(view, "#s-latency details td", "260 ms")
    assert has_element?(view, "#s-latency .a2ui-x span", "Dec 11")

    bars = %{
      "id" => "latency",
      "component" => "Chart",
      "variant" => "bar",
      "series" => [%{"label" => "p95", "points" => %{"@path" => "/p95"}}]
    }

    area = %{
      "id" => "load",
      "component" => "Chart",
      "variant" => "area",
      "series" => [%{"label" => "load", "points" => points.([-1, 2.5])}]
    }

    send(
      view.pid,
      {:add,
       [
         components([
           %{"id" => "root", "component" => "Column", "children" => ["latency", "load"]},
           bars,
           area
         ])
       ]}
    )

    assert has_element?(view, ~s(#s-latency rect.bar[height="666.67"]))

    refute has_element?(view, "#s-latency .a2ui-legend")
    assert has_element?(view, "#s-load path.fill[d$=Z]")
    assert has_element?(view, "#s-load .a2ui-y span", "-1")
  end

  defp link_button(id, url),
    do: %{
      "id" => id,
      "component" => "Button",
      "child" => "#{id}Label",
      "action" => %{"functionCall" => %{"@call" => "openUrl", "args" => %{"url" => url}}}
    }

  test "draws a table whose rows stream in, and labeled values" do
    create = %{
      "version" => "1.0",
      "createSurface" => %{
        "surfaceId" => "form",
        "catalogId" => @wardrik,
        "dataModel" => %{"orders" => [], "status" => "open"}
      }
    }

    table = %{
      "id" => "orders",
      "component" => "Table",
      "title" => "Open orders",
      "columns" => [
        %{"key" => "id", "label" => "Order"},
        %{"key" => "total", "label" => "Total", "align" => "end"}
      ],
      "rows" => %{"@path" => "/orders"}
    }

    facts = %{
      "id" => "facts",
      "component" => "KeyValue",
      "title" => "Order A-1",
      "items" => [%{"label" => "Status", "value" => %{"@path" => "/status"}}]
    }

    view =
      open([
        create,
        components([
          %{"id" => "root", "component" => "Column", "children" => ["facts", "orders"]},
          facts,
          table
        ])
      ])

    assert has_element?(view, "#s-orders figcaption", "Open orders")
    assert has_element?(view, "#s-orders th.num", "Total")
    refute has_element?(view, "#s-orders tbody tr")
    assert has_element?(view, "#s-facts figcaption", "Order A-1")
    assert has_element?(view, "#s-facts dt", "Status")
    assert has_element?(view, "#s-facts dd", "open")

    update = %{
      "version" => "1.0",
      "updateDataModel" => %{
        "surfaceId" => "form",
        "path" => "/orders",
        "value" => [%{"id" => "A-1", "total" => 12}]
      }
    }

    send(view.pid, {:add, [update]})

    assert has_element?(view, "#s-orders tbody td", "A-1")
    assert has_element?(view, "#s-orders tbody td.num", "12")
  end
end
