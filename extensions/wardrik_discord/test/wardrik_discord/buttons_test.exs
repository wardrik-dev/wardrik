defmodule WardrikDiscord.ButtonsTest do
  use ExUnit.Case, async: false
  use Mimic

  import WardrikDiscord.Test.Discord

  alias Wardrik.Chat.Outbound
  alias WardrikDiscord.NextSteps
  alias WardrikDiscord.Payloads

  setup :set_mimic_global
  setup :start_wardrik

  setup context do
    define(context.owner, "acme/triage",
      channels: ["discord"],
      tools: ["tools"],
      policy: "careful"
    )

    {:ok, workspace} = WardrikDiscord.workspace(context.channel)
    %{workspace: workspace}
  end

  defp outbound(fields) do
    struct!(
      Outbound,
      [
        installation: %{workspace: "app"},
        agent: "acme/triage",
        conversation: "discord.app.C1.100",
        room: "C1",
        thread: "100",
        run: "r1",
        body: {:reply, "", []}
      ] ++ fields
    )
  end

  test "asks a suggested question when someone presses it, and drops the buttons", context do
    answers([answer("Here it is.")])

    :ok =
      Wardrik.Chat.Rooms.start(context.workspace, room: "C1", thread: "T9", agent: "acme/triage")

    [%{components: [button]}] =
      NextSteps.rows(context.workspace, outbound(prompts: ["Draft it"], thread: "T9"))

    assert %{label: "Draft it", custom_id: "wardrik_prompt:" <> _ = custom_id} = button

    feedback = %{"type" => 1, "components" => [%{"custom_id" => "wardrik_feedback:positive:k"}]}
    prompts = %{"type" => 1, "components" => [%{"custom_id" => custom_id}]}

    press(
      context,
      build_press(custom_id, "U3",
        channel: "T9",
        message: %{"content" => "Done.", "components" => [prompts, feedback]}
      )
    )

    assert_receive {:discord, "POST", "/interactions/" <> _,
                    %{"type" => 7, "data" => %{"components" => [kept]}}},
                   1_000

    assert kept == feedback

    assert_receive {:discord, "POST", "/channels/T9/messages",
                    %{"content" => "<@U3> asked: Draft it"}},
                   1_000

    assert_receive {:discord, "POST", "/channels/T9/messages", %{"content" => "Here it is."}},
                   1_000

    assert NextSteps.rows(context.workspace, outbound(prompts: [])) == []
  end

  test "says a question isn't offered once its key is gone", context do
    press(context, build_press("wardrik_prompt:gone", "U3"))

    assert_receive {:discord, "POST", "/interactions/" <> _,
                    %{"data" => %{"content" => "That question isn't offered anymore."}}},
                   1_000
  end

  test "denies a call at once, and tells someone who may not decide so", context do
    answers([calling("call_1", "echo", %{"text" => "hi"}), answer("Fine.")])
    post(context, message("<@999> echo hi", "100"))
    assert_receive {:discord, "POST", "/channels/C1/messages", %{"content" => "👋" <> _}}, 1_000

    assert_receive {:discord, "POST", "/channels/100/messages",
                    %{"content" => "Waiting" <> _, "components" => components}},
                   1_000

    [_approve, deny, _approve_note, deny_note] = list_buttons(components)

    press(context, build_press(deny_note, "U2", channel: "100"))

    assert_receive {:discord, "POST", "/interactions/" <> _,
                    %{"type" => 9, "data" => %{"title" => "Deny with a note"}}},
                   1_000

    press(context, build_press(deny, "U2", channel: "100"))

    assert_receive {:discord, "POST", "/interactions/" <> _,
                    %{"type" => 4, "data" => %{"content" => refused}}},
                   1_000

    refute refused =~ "Denied"

    press(context, build_press(deny, "U3", channel: "100"))

    assert_receive {:discord, "POST", "/interactions/" <> _,
                    %{"type" => 7, "data" => %{"content" => denied}}},
                   1_000

    assert denied =~ "Denied `echo` by <@U3>"
  end

  test "opens a form for the phrase when someone approves a call that asks for one", context do
    key =
      Payloads.put(context.workspace, %{
        "g" => "acme/triage",
        "c" => "discord.app.C1.100",
        "i" => "call_1",
        "n" => "delete",
        "p" => "DO IT!"
      })

    press(context, build_press("wardrik_approve_phrase:" <> key, "U3"))

    assert_receive {:discord, "POST", "/interactions/" <> _,
                    %{
                      "type" => 9,
                      "data" => %{
                        "title" => "Approve",
                        "custom_id" => "wardrik_approve:" <> ^key,
                        "components" => [
                          %{"label" => "Type DO IT! to approve", "component" => phrase},
                          %{"label" => "A note for the agent"}
                        ]
                      }
                    }},
                   1_000

    assert %{"custom_id" => "phrase", "required" => true} = phrase
  end

  test "shows an Approve that asks for the phrase on a call that asks for one", context do
    call = %Wardrik.Chat.Waiting{
      agent: "acme/triage",
      conversation: "discord.app.C1.100",
      interrupt: %Wardrik.Interrupt{
        id: "call_1",
        reason: :tool_challenge,
        message: "Delete 4 contacts?",
        name: "delete",
        phrase: "DO IT!"
      }
    }

    [%{components: [%{components: buttons}]}] =
      WardrikDiscord.Waiting.messages(context.workspace, [call], heading: "Waiting")

    assert [
             %{label: "Approve", custom_id: "wardrik_approve_phrase:" <> _},
             %{label: "Deny"},
             %{label: "Deny with a note"}
           ] = buttons
  end

  test "tells whoever presses Show link where to sign in, or why not", context do
    key =
      Payloads.put(context.workspace, %{
        "g" => "acme/triage",
        "c" => "discord.app.C1.100",
        "i" => "call_1",
        "n" => "inbox"
      })

    press(context, build_press("wardrik_link:" <> key, "U3"))

    assert_receive {:discord, "POST", "/interactions/" <> _,
                    %{"type" => 4, "data" => %{"flags" => 64}}},
                   1_000

    press(context, build_press("wardrik_link:" <> key, "U9"))

    assert_receive {:discord, "POST", "/interactions/" <> _,
                    %{"data" => %{"content" => "Nobody here knows you yet."}}},
                   1_000
  end

  test "leaves alone presses it doesn't know", context do
    press(context, build_press("other_app", "U3"))
    press(context, build_press("wardrik_nokey", "U3"))
    press(context, build_press("wardrik_feedback:sideways", "U3"))
    pressed = build_press("x", "U3")
    press(context, Map.delete(pressed, "data"))

    refute_receive {:discord, "POST", "/interactions/" <> _, _}, 300
  end

  test "shows the agents to choose from when asked for another", context do
    post(context, message("<@999> hi", "100"))
    assert_receive {:discord, "POST", "/channels/C1/messages", %{"content" => "👋" <> _}}, 1_000

    press(context, build_press("wardrik_room_more:choose", "U3"))

    assert_receive {:discord, "POST", "/interactions/" <> _,
                    %{"data" => %{"content" => "Which agent" <> _}}},
                   1_000

    press(context, build_press("wardrik_room_agent", "U3", data: %{"values" => ["acme/nope"]}))

    assert_receive {:discord, "POST", "/interactions/" <> _,
                    %{
                      "type" => 4,
                      "data" => %{"content" => "That agent isn't offered here anymore."}
                    }},
                   1_000
  end

  test "keeps track of threads the gateway hears of", context do
    answers([answer("Hello."), answer("In T7."), answer("In T6.")])
    post(context, message("<@999> hi", "100"))
    assert_receive {:discord, "POST", "/channels/100/messages", %{"content" => "Hello."}}, 1_000

    send(
      context.gateway,
      {:dispatch, "THREAD_CREATE", %{"id" => "T7", "type" => 11, "parent_id" => "C1"}, 9}
    )

    send(
      context.gateway,
      {:dispatch, "THREAD_LIST_SYNC",
       %{"threads" => [%{"id" => "T6", "type" => 12, "parent_id" => "C1"}]}, 10}
    )

    send(context.gateway, {:dispatch, "CHANNEL_CREATE", %{"id" => "C5", "type" => 0}, 11})

    post(context, message("<@999> here", "101", channel_id: "T7"))
    assert_receive {:discord, "POST", "/channels/T7/messages", %{"content" => "In T7."}}, 1_000
    refute_received {:discord, "GET", "/channels/T7", _}
  end

  test "says when it can't find the channel a notice names", context do
    notice = %Wardrik.Notice{
      agent: "acme/triage",
      kind: :failed,
      at: DateTime.utc_now(),
      reason: "x"
    }

    {:ok, {WardrikDiscord, options}} =
      Wardrik.Operations.Channels.fetch(context.wardrik, "discord")

    missing = %Wardrik.Channel.Notification{workspace: "*", room: "#nowhere", notice: notice}

    assert WardrikDiscord.notify(missing, options) ==
             {:error, "the bot is in no server with a channel #nowhere"}

    several = %{missing | room: "#general"}
    assert WardrikDiscord.notify(several, options) == :ok

    by_id = %{missing | room: "C1"}
    assert WardrikDiscord.notify(by_id, options) == :ok

    assert_receive {:discord, "POST", "/channels/C1/messages",
                    %{"content" => "⚠️ `acme/triage`" <> _}}
  end

  test "says what a run said, and takes its eyes off a message when it stops", context do
    channel = context.channel
    said = outbound(body: {:said, "Looked it up."}, thread: "T9")
    assert WardrikDiscord.deliver(said, channel) == :ok
    assert_receive {:discord, "POST", "/channels/T9/messages", %{"content" => "-# Looked it up."}}

    stopped = outbound(body: {:stopped, ["100", "101"]})
    assert WardrikDiscord.deliver(stopped, channel) == :ok
    assert_receive {:discord, "DELETE", "/channels/C1/messages/100/reactions/" <> _, _}
    assert_receive {:discord, "DELETE", "/channels/100/messages/101/reactions/" <> _, _}

    surface = outbound(body: {:surface, "s1", []})
    assert {:skip, "its messages don't make a surface"} = WardrikDiscord.deliver(surface, channel)
  end
end
