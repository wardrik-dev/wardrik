defmodule WardrikSlack.SurfacesTest do
  use ExUnit.Case, async: true

  alias WardrikSlack.Surfaces

  @catalog "https://wardrik.tech/a2ui/v1/catalog.json"

  defp create(id \\ "order"),
    do: %{"version" => "1.0", "createSurface" => %{"surfaceId" => id, "catalogId" => @catalog}}

  defp components(components, id \\ "order"),
    do: %{
      "version" => "1.0",
      "updateComponents" => %{"surfaceId" => id, "components" => components}
    }

  defp data(value, id \\ "order"),
    do: %{"version" => "1.0", "updateDataModel" => %{"surfaceId" => id, "value" => value}}

  defp draw(messages, opts \\ []) do
    {:ok, surface} = Surfaces.build(messages)

    opts
    |> Keyword.merge(agent: "agt_1", conversation: "c 1")
    |> then(&Surfaces.message(surface, &1))
  end

  test "lays out text, an input bound to the data model and a button that carries its place" do
    messages = [
      create(),
      components([
        %{"id" => "root", "component" => "Column", "children" => ["title", "note", "go", "site"]},
        %{"id" => "title", "component" => "Text", "text" => "# Order"},
        %{
          "id" => "note",
          "component" => "TextField",
          "label" => "Note",
          "value" => %{"@path" => "/note"}
        },
        %{"id" => "go_label", "component" => "Text", "text" => "Approve"},
        %{
          "id" => "go",
          "component" => "Button",
          "child" => "go_label",
          "variant" => "primary",
          "action" => %{"event" => %{"name" => "approve"}}
        },
        %{"id" => "site_label", "component" => "Text", "text" => "Site"},
        %{
          "id" => "site",
          "component" => "Button",
          "child" => "site_label",
          "action" => %{
            "functionCall" => %{"@call" => "openUrl", "args" => %{"url" => "https://acme.test"}}
          }
        }
      ]),
      data(%{"note" => "Rush"})
    ]

    assert %{blocks: [title, input, %{type: "actions", elements: [go, site]}]} = draw(messages)
    assert %{type: "markdown", text: "# Order"} = title

    assert %{
             type: "input",
             optional: true,
             element: %{type: "plain_text_input", action_id: "text:/note", initial_value: "Rush"}
           } = input

    assert %{style: "primary", action_id: "wardrik_a2ui_act:" <> _name} = go

    assert JSON.decode!(go.value) == %{
             "a" => "agt_1",
             "c" => "c 1",
             "s" => "order",
             "id" => "go",
             "p" => "/",
             "i" => []
           }

    assert %{value: "link", url: "https://acme.test"} = site
  end

  test "shows a chart's title and each series' latest value, with a link to the chat" do
    messages = [
      create(),
      components([
        %{
          "id" => "root",
          "component" => "Chart",
          "title" => "Sales & refunds",
          "unit" => "USD",
          "series" => [%{"label" => "Sales", "points" => %{"@path" => "/sales"}}]
        }
      ]),
      data(%{
        "sales" => [
          %{"t" => "2026-12-01T10:00:00Z", "v" => 3},
          %{"t" => "2026-12-02T10:00:00Z", "v" => 5}
        ]
      })
    ]

    assert %{blocks: [%{type: "section", text: %{text: text}}]} =
             draw(messages, dashboard: "https://acme.test/web/chat/")

    assert text =~ "*Sales &amp; refunds*"
    assert text =~ "Sales: 5 USD"

    assert text =~
             "<https://acme.test/web/chat/agt_1?conversation=c+1|See the chart on the dashboard>"
  end

  test "shows a table as fixed-width rows, and labeled values as fields" do
    rows = for n <- 1..22, do: %{"id" => "A-#{n}", "total" => n * 10}

    messages = [
      create(),
      components([
        %{"id" => "root", "component" => "Column", "children" => ["facts", "orders"]},
        %{
          "id" => "facts",
          "component" => "KeyValue",
          "title" => "Order A-1",
          "items" => [%{"label" => "Status", "value" => "<open>"}]
        },
        %{
          "id" => "orders",
          "component" => "Table",
          "title" => "Orders",
          "columns" => [
            %{"key" => "id", "label" => "Order"},
            %{"key" => "total", "label" => "Total", "align" => "end"}
          ],
          "rows" => %{"@path" => "/orders"}
        }
      ]),
      data(%{"orders" => rows})
    ]

    assert %{blocks: [heading, facts, %{type: "section", text: %{text: text}}]} =
             draw(messages, dashboard: "https://acme.test/web/chat/")

    assert %{type: "section", text: %{text: "*Order A-1*"}} = heading
    assert %{type: "section", fields: [%{type: "mrkdwn", text: "*Status*\n&lt;open&gt;"}]} = facts
    assert text =~ "*Orders*\n```\nOrder  Total\nA-1       10\n"
    assert text =~ "A-20     200\n```\nAnd 2 more rows."
    refute text =~ "A-21"
    assert text =~ "|See the whole table on the dashboard>"
  end

  test "draws a picker for one option unless it allows several, and a filterable one as a menu" do
    options = [%{"label" => "us", "value" => "us"}, %{"label" => "eu", "value" => "eu"}]
    pick = &Map.merge(%{"component" => "ChoicePicker", "options" => options}, &1)

    messages = [
      create(),
      components([
        %{"id" => "root", "component" => "Column", "children" => ["one", "many", "found"]},
        pick.(%{"id" => "one", "value" => %{"@path" => "/one"}}),
        pick.(%{
          "id" => "many",
          "variant" => "multipleSelection",
          "value" => %{"@path" => "/many"}
        }),
        pick.(%{"id" => "found", "filterable" => true, "value" => %{"@path" => "/found"}})
      ])
    ]

    %{blocks: blocks} = draw(messages)
    types = for %{type: "input", element: element} <- blocks, do: element.type

    assert types == ["radio_buttons", "checkboxes", "static_select"]
  end

  test "turns a slider into a number input bounded to its range, and shows an unbound input's value" do
    messages = [
      create(),
      components([
        %{
          "id" => "root",
          "component" => "Row",
          "children" => ["size", "fixed", "picked", "none"]
        },
        %{
          "id" => "size",
          "component" => "Slider",
          "label" => "Size",
          "min" => 1,
          "max" => 9,
          "value" => %{"@path" => "/size"}
        },
        %{"id" => "fixed", "component" => "TextField", "label" => "Fixed", "value" => "Same"},
        choose_fixed("picked", ["us", "eu"]),
        choose_fixed("none", [])
      ]),
      data(%{"size" => 4})
    ]

    assert %{blocks: [size, fixed, picked, none]} = draw(messages)

    assert %{
             element: %{
               type: "number_input",
               action_id: "number:/size",
               min_value: "1",
               max_value: "9",
               initial_value: "4"
             }
           } = size

    assert %{type: "section", text: %{text: "*Fixed*\nSame"}} = fixed
    assert %{text: %{text: "*Region*\nus, eu"}} = picked
    assert %{text: %{text: "*Region*\n-"}} = none
  end

  defp choose_fixed(id, value),
    do: %{
      "id" => id,
      "component" => "ChoicePicker",
      "label" => "Region",
      "options" => [%{"label" => "us", "value" => "us"}, %{"label" => "eu", "value" => "eu"}],
      "value" => value
    }

  test "lays out media, layouts and each kind of input" do
    many = for n <- 1..12, do: %{"label" => "Option #{n}", "value" => "o#{n}"}

    messages = [
      create(),
      components([
        %{
          "id" => "root",
          "component" => "Column",
          "children" => ["note", "pic", "clip", "sound", "icon", "card", "tabs", "modal"]
        },
        %{"id" => "note", "component" => "Text", "text" => "a < b", "variant" => "caption"},
        %{"id" => "pic", "component" => "Image", "url" => "https://acme.test/a.png"},
        %{"id" => "clip", "component" => "Video", "url" => "https://acme.test/a.mp4"},
        %{"id" => "sound", "component" => "AudioPlayer", "url" => "https://acme.test/a.mp3"},
        %{"id" => "icon", "component" => "Icon", "name" => "mail"},
        %{"id" => "card", "component" => "Card", "child" => "form"},
        %{
          "id" => "form",
          "component" => "List",
          "children" => ["agree", "size", "tags", "day", "at", "when", "empty"]
        },
        %{
          "id" => "agree",
          "component" => "CheckBox",
          "label" => "Agree",
          "value" => %{"@path" => "/agree"}
        },
        %{
          "id" => "size",
          "component" => "ChoicePicker",
          "label" => "Size",
          "variant" => "mutuallyExclusive",
          "options" => [
            %{"label" => "Small", "value" => "s"},
            %{"label" => "Large", "value" => "l"}
          ],
          "value" => %{"@path" => "/size"}
        },
        %{
          "id" => "tags",
          "component" => "ChoicePicker",
          "variant" => "multipleSelection",
          "options" => many,
          "value" => %{"@path" => "/tags"}
        },
        %{"id" => "day", "component" => "DateTimeInput", "value" => %{"@path" => "/day"}},
        %{
          "id" => "at",
          "component" => "DateTimeInput",
          "enableTime" => true,
          "enableDate" => false,
          "value" => %{"@path" => "/at"}
        },
        %{
          "id" => "when",
          "component" => "DateTimeInput",
          "enableTime" => true,
          "enableDate" => true,
          "value" => %{"@path" => "/when"}
        },
        %{"id" => "empty", "component" => "Text", "text" => ""},
        %{
          "id" => "tabs",
          "component" => "Tabs",
          "tabs" => [%{"title" => "First", "child" => "first"}]
        },
        %{"id" => "first", "component" => "Text", "text" => "In the first tab"},
        %{"id" => "modal", "component" => "Modal", "trigger" => "open", "content" => "inside"},
        %{"id" => "open_label", "component" => "Text", "text" => "Open"},
        %{
          "id" => "open",
          "component" => "Button",
          "child" => "open_label",
          "action" => %{"event" => %{"name" => "open"}}
        },
        %{"id" => "inside", "component" => "Divider"}
      ]),
      data(%{
        "agree" => true,
        "size" => ["l"],
        "tags" => ["o2"],
        "day" => "2026-12-21",
        "at" => "10:30",
        "when" => "2026-12-21T10:30:00Z"
      })
    ]

    %{blocks: blocks} = draw(messages)
    types = Enum.map(blocks, & &1.type)

    assert ["context", "image", "section", "section" | _rest] = types
    assert "divider" in types
    assert hd(blocks).elements == [%{type: "mrkdwn", text: "a &lt; b"}]

    elements = for %{type: "input", element: element} <- blocks, do: element

    assert [
             %{type: "checkboxes", initial_options: [_agree]},
             %{type: "radio_buttons", initial_option: %{value: "l"}},
             %{type: "multi_static_select", initial_options: [%{value: "o2"}]},
             %{type: "datepicker", initial_date: "2026-12-21"},
             %{type: "timepicker"},
             %{type: "datetimepicker", initial_date_time: _unix}
           ] = elements

    text = JSON.encode!(blocks)
    assert text =~ "Watch the video"
    assert text =~ "Play the audio"
    assert text =~ "*First*"
    assert text =~ "In the first tab"
  end

  test "says when messages delete the surface, or can't be applied" do
    delete = %{"version" => "1.0", "deleteSurface" => %{"surfaceId" => "order"}}
    assert Surfaces.build([create(), delete]) == :deleted
    assert Surfaces.build([data(%{})]) == :error
  end
end
