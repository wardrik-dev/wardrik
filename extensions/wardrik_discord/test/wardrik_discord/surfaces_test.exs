defmodule WardrikDiscord.SurfacesTest do
  use ExUnit.Case, async: false
  use Mimic

  import WardrikDiscord.Test.Discord

  alias WardrikDiscord.Surfaces

  setup :set_mimic_global
  setup :start_wardrik

  @catalog "https://wardrik.tech/a2ui/v1/catalog.json"
  @place %{agent: "acme/triage", conversation: "discord.app.C1.100", room: "C1"}

  defp create(id \\ "order", extra \\ %{}),
    do: %{
      "version" => "1.0",
      "createSurface" => Map.merge(%{"surfaceId" => id, "catalogId" => @catalog}, extra)
    }

  defp components(components, id \\ "order"),
    do: %{
      "version" => "1.0",
      "updateComponents" => %{"surfaceId" => id, "components" => components}
    }

  defp data(value, id \\ "order"),
    do: %{"version" => "1.0", "updateDataModel" => %{"surfaceId" => id, "value" => value}}

  defp draw(context, messages, opts \\ []) do
    {:ok, workspace} = WardrikDiscord.workspace(context.channel)
    {:ok, surface} = Surfaces.build(messages)
    Surfaces.message(workspace, surface, @place, opts)
  end

  defp label(id, text), do: %{"id" => id, "component" => "Text", "text" => text}

  defp button(id, label, action, extra \\ %{}),
    do:
      Map.merge(
        %{"id" => id, "component" => "Button", "child" => label, "action" => action},
        extra
      )

  defp bind_input(id, component, extra),
    do:
      Map.merge(
        %{"id" => id, "component" => component, "value" => %{"@path" => "/" <> id}},
        extra
      )

  test "lays out text and buttons, with a link button for a URL", context do
    messages = [
      create(),
      components([
        %{"id" => "root", "component" => "Column", "children" => ["title", "go", "site"]},
        label("title", "# Order"),
        label("go_label", "Approve"),
        button("go", "go_label", %{"event" => %{"name" => "approve"}}, %{"variant" => "primary"}),
        label("site_label", "Site"),
        button("site", "site_label", %{
          "functionCall" => %{"@call" => "openUrl", "args" => %{"url" => "https://acme.test"}}
        })
      ])
    ]

    assert %{content: "# Order", embeds: [], components: [%{type: 1, components: [go, site]}]} =
             draw(context, messages)

    assert %{style: 1, label: "Approve", custom_id: "wardrik_a2ui_act:" <> _key} = go
    assert %{style: 5, label: "Site", url: "https://acme.test"} = site
  end

  test "shows a chart, a table, labeled values and media as text", context do
    rows = for n <- 1..22, do: %{"name" => "row #{n}", "count" => n}

    messages = [
      create(),
      components([
        %{
          "id" => "root",
          "component" => "Column",
          "children" => ~w(chart table pairs card tabs picture video icon divider caption)
        },
        %{
          "id" => "chart",
          "component" => "Chart",
          "title" => "Signups",
          "unit" => "people",
          "series" => [
            %{"label" => "Daily", "points" => %{"@path" => "/daily"}},
            %{"label" => "Empty", "points" => %{"@path" => "/none"}}
          ]
        },
        %{
          "id" => "table",
          "component" => "Table",
          "title" => "Stock",
          "rows" => %{"@path" => "/rows"},
          "columns" => [
            %{"label" => "Name", "key" => "name"},
            %{"label" => "Count", "key" => "count", "align" => "end"}
          ]
        },
        %{
          "id" => "pairs",
          "component" => "KeyValue",
          "title" => "Order",
          "items" => [%{"label" => "Total", "value" => "$12"}]
        },
        %{"id" => "card", "component" => "Card", "child" => "inside"},
        label("inside", "In a card"),
        %{
          "id" => "tabs",
          "component" => "Tabs",
          "tabs" => [%{"title" => "First", "child" => "tab_text"}]
        },
        label("tab_text", "Tab text"),
        %{"id" => "picture", "component" => "Image", "url" => "https://acme.test/a.png"},
        %{"id" => "video", "component" => "Video", "url" => "https://acme.test/a.mp4"},
        %{"id" => "icon", "component" => "Icon", "name" => "star"},
        %{"id" => "divider", "component" => "Divider"},
        %{"id" => "caption", "component" => "Text", "variant" => "caption", "text" => "small"}
      ]),
      data(%{
        "rows" => rows,
        "daily" => [%{"t" => "2026-12-01T10:00:00Z", "v" => 4}],
        "none" => []
      })
    ]

    %{content: content, embeds: embeds} =
      draw(context, messages, dashboard: "https://agents.test/web/chat")

    assert content =~ "**Signups**\nDaily: 4 people\nEmpty: no data"

    assert content =~
             "[See the chart on the dashboard](https://agents.test/web/chat/acme%2Ftriage?"

    assert content =~ "**Stock**\n```\nName    Count\nrow 1       1"
    assert content =~ "And 2 more rows.\n[See the whole table on the dashboard]"
    assert content =~ "**Order**\n**Total**: $12"
    assert content =~ "In a card"
    assert content =~ "**First**\nTab text"
    assert content =~ "[Watch the video](https://acme.test/a.mp4)"
    assert content =~ "-# small"
    assert embeds == [%{image: %{url: "https://acme.test/a.png"}}]
  end

  test "draws menus for choices and a Fill in button for text, numbers and dates", context do
    options = [%{"label" => "A", "value" => "a"}, %{"label" => "B", "value" => "b"}]

    messages = [
      create(),
      components([
        %{
          "id" => "root",
          "component" => "Column",
          "children" => ~w(pick many agree note count day fixed)
        },
        bind_input("pick", "ChoicePicker", %{
          "label" => "Pick",
          "options" => options,
          "variant" => "mutuallyExclusive"
        }),
        bind_input("many", "ChoicePicker", %{
          "options" => options,
          "variant" => "multipleSelection"
        }),
        bind_input("agree", "CheckBox", %{"label" => "Agree"}),
        bind_input("note", "TextField", %{"label" => "Note", "variant" => "longText"}),
        bind_input("count", "Slider", %{"label" => "Count", "max" => 10}),
        bind_input("day", "DateTimeInput", %{"label" => "Day"}),
        %{"id" => "fixed", "component" => "TextField", "label" => "Fixed", "value" => "as is"}
      ]),
      data(%{"pick" => ["b"], "note" => "Rush", "agree" => true})
    ]

    %{content: content, components: [pick, many, agree, fill]} = draw(context, messages)

    assert %{components: [%{type: 3, max_values: 1, placeholder: "Pick", options: [a, b]}]} = pick
    assert %{default: false} = a
    assert %{default: true, value: "b"} = b
    assert %{components: [%{type: 3, min_values: 0, max_values: 2}]} = many
    assert %{components: [%{options: [%{value: "true", default: true}, _no]}]} = agree
    assert %{components: [%{label: "Fill in", custom_id: "wardrik_a2ui_fill:" <> _key}]} = fill
    assert content =~ "**Note**: Rush"
    assert content =~ "**Fixed**: as is"
  end

  test "says when messages delete the surface, or can't be applied" do
    delete = %{"version" => "1.0", "deleteSurface" => %{"surfaceId" => "order"}}
    assert Surfaces.build([create(), delete]) == :deleted
    assert Surfaces.build([data(%{})]) == :error
  end

  describe "in a thread" do
    setup context do
      define(context.owner, "acme/triage", channels: ["discord"])
      :ok
    end

    defp show_surface(context, messages) do
      answers([
        calling("call_1", "show", %{messages: messages}),
        answer("Shown."),
        answer("Got it.")
      ])

      post(context, message("<@999> hi", "100"))

      assert_receive {:discord, "POST", "/channels/C1/messages", %{"content" => "👋" <> _}},
                     1_000

      assert_receive {:discord, "POST", "/channels/100/messages",
                      %{"components" => [_ | _] = rows} = shown},
                     1_000

      {shown, rows}
    end

    test "sends a click with what was chosen and filled in, and refuses one whose checks fail",
         context do
      options = [%{"label" => "A", "value" => "a"}, %{"label" => "B", "value" => "b"}]
      required = %{"@call" => "required", "args" => %{"value" => %{"@path" => "/note"}}}

      surface = [
        create("form", %{"sendDataModel" => true}),
        components(
          [
            %{"id" => "root", "component" => "Column", "children" => ~w(pick note count go)},
            bind_input("pick", "ChoicePicker", %{
              "options" => options,
              "variant" => "mutuallyExclusive"
            }),
            bind_input("note", "TextField", %{"label" => "Note"}),
            bind_input("count", "TextField", %{"label" => "Count", "variant" => "number"}),
            label("go_label", "Send"),
            button("go", "go_label", %{"event" => %{"name" => "send"}}, %{
              "@checks" => [%{"condition" => required, "message" => "Write a note first."}]
            })
          ],
          "form"
        )
      ]

      {shown, [menu_row, button_row]} = show_surface(context, surface)
      [%{"custom_id" => menu}] = menu_row["components"]
      [%{"custom_id" => go}, %{"custom_id" => fill}] = button_row["components"]
      message = %{"id" => "M9", "components" => [menu_row, button_row]}

      press(context, build_press(go, "U3", channel: "100", message: message))

      assert_receive {:discord, "POST", "/interactions/" <> _,
                      %{"type" => 4, "data" => %{"content" => "Write a note first."}}},
                     1_000

      press(context, build_press(menu, "U3", channel: "100", data: %{"values" => ["b"]}))

      assert_receive {:discord, "POST", "/interactions/" <> _,
                      %{"type" => 7, "data" => %{"components" => [chosen, _buttons]}}},
                     1_000

      assert [%{"options" => [%{"default" => false}, %{"default" => true}]}] =
               chosen["components"]

      press(context, build_press(fill, "U3", channel: "100"))

      assert_receive {:discord, "POST", "/interactions/" <> _,
                      %{"type" => 9, "data" => %{"components" => [note, count]}}},
                     1_000

      assert %{"label" => "Note", "component" => %{"custom_id" => "f0"}} = note
      assert %{"label" => "Count", "component" => %{"custom_id" => "f1"}} = count

      form =
        fill
        |> build_press("U3", channel: "100")
        |> Map.put("type", 5)
        |> Map.put("data", %{
          "custom_id" => fill,
          "components" => [
            %{
              "type" => 18,
              "component" => %{"type" => 4, "custom_id" => "f0", "value" => "Rush"}
            },
            %{"type" => 18, "component" => %{"type" => 4, "custom_id" => "f1", "value" => "3"}}
          ]
        })

      press(context, form)

      assert_receive {:discord, "POST", "/interactions/" <> _,
                      %{"type" => 7, "data" => %{"content" => content}}},
                     1_000

      assert content =~ "**Note**: Rush"
      assert content =~ "**Count**: 3"

      press(context, build_press(go, "U3", channel: "100", message: message))

      assert_receive {:discord, "POST", "/interactions/" <> _, %{"type" => 6}}, 1_000

      assert_receive {:discord, "POST", "/channels/100/messages",
                      %{"content" => "<@U3> clicked **Send**."}},
                     1_000

      assert_receive {:discord, "POST", "/channels/100/messages", %{"content" => "Got it."}},
                     1_000

      assert shown["content"] =~ "**Note**: -"
    end

    test "says a click went nowhere once the surface is gone", context do
      surface = [
        create(),
        components([
          %{"id" => "root", "component" => "Column", "children" => ["go"]},
          label("go_label", "Go"),
          button("go", "go_label", %{"event" => %{"name" => "go"}})
        ])
      ]

      {_shown, [row]} = show_surface(context, surface)
      [%{"custom_id" => go}] = row["components"]

      press(context, build_press("wardrik_a2ui_act:unknown", "U3", channel: "100"))

      assert_receive {:discord, "POST", "/interactions/" <> _,
                      %{"data" => %{"content" => "This surface is no longer shown" <> _}}},
                     1_000

      press(context, build_press("wardrik_a2ui_choose:unknown", "U3", channel: "100"))
      assert_receive {:discord, "POST", "/interactions/" <> _, %{"type" => 4}}, 1_000

      press(context, build_press("wardrik_a2ui_fill:unknown", "U3", channel: "100"))
      assert_receive {:discord, "POST", "/interactions/" <> _, %{"type" => 4}}, 1_000

      press(context, build_press(go, "U3", channel: "100"))
      assert_receive {:discord, "POST", "/interactions/" <> _, %{"type" => 6}}, 1_000

      assert_receive {:discord, "POST", "/channels/100/messages",
                      %{"content" => "<@U3> clicked **a button**."}},
                     1_000
    end
  end
end
