defmodule WardrikTelegramTest do
  use ExUnit.Case, async: false
  use Mimic

  import WardrikTelegram.Test.Telegram

  @group "-1007"
  @assistant [agents: {WardrikTelegram.Test.Assistant, agent: "acme/triage"}]

  setup :set_mimic_global
  setup :start_wardrik

  defp bind(context) do
    push(context, "message", message("@helper_bot hi", 100))
    assert_receive {:telegram, "sendMessage", %{"text" => "👋" <> _}}, 2_000
  end

  test "checks the token it's given, and gives the links that open the bot", context do
    req_options = [req_options: context.channel.options[:req_options]]

    assert WardrikTelegram.check([token: "1:telegram-test"] ++ req_options) ==
             {:ok,
              "posts as @helper_bot; start a chat with it at https://t.me/helper_bot, or add it " <>
                "to a group at https://t.me/helper_bot?startgroup=true"}

    assert WardrikTelegram.check([token: "refused"] ++ req_options) ==
             {:error, "Telegram refused its token: Unauthorized (401)"}
  end

  test "refuses options it doesn't take", context do
    assert_raise NimbleOptions.ValidationError, fn ->
      WardrikTelegram.children(%{context.channel | options: [webhook: true]})
    end
  end

  describe "groups" do
    test "binds the one agent offered when someone mentions the bot, and answers", context do
      define(context.owner, "acme/triage", channels: ["telegram"])
      answers([answer("**Hello.**")])
      push(context, "message", message("@Helper_Bot hi", 100))

      assert_receive {:telegram, "sendMessage",
                      %{
                        "chat_id" => @group,
                        "text" => "👋 <b>acme/triage</b> answers here now." <> _,
                        "reply_parameters" => %{"message_id" => 100}
                      } = bound},
                     2_000

      assert "wardrik_room_answers:everything" in list_buttons(bound)

      assert_receive {:telegram, "setMessageReaction",
                      %{"message_id" => 100, "reaction" => [%{"emoji" => "👀"}]}},
                     2_000

      assert_receive {:telegram, "sendRichMessage",
                      %{
                        "chat_id" => @group,
                        "rich_message" => %{"markdown" => "**Hello.**"},
                        "reply_parameters" => %{"message_id" => 100}
                      }},
                     2_000

      assert_receive {:telegram, "setMessageReaction", %{"message_id" => 100, "reaction" => []}},
                     2_000
    end

    test "goes on with a conversation when someone replies to it, without a mention", context do
      define(context.owner, "acme/triage", channels: ["telegram"])
      answers([answer("Hello."), answer("Still here.")])
      bind(context)
      assert_receive {:telegram, "sendRichMessage", _hello}, 2_000

      push(
        context,
        "message",
        message("and then?", 102, reply_to_message: %{"message_id" => 1_002})
      )

      assert_receive {:telegram, "sendRichMessage",
                      %{
                        "rich_message" => %{"markdown" => "Still here."},
                        "reply_parameters" => %{"message_id" => 102}
                      }},
                     2_000

      assert {:ok, "100"} = WardrikTelegram.Threads.find(context.workspace, @group, "102")
    end

    test "leaves alone what isn't for the bot", context do
      define(context.owner, "acme/triage", channels: ["telegram"])
      answers([answer("Hello.")])
      bind(context)
      assert_receive {:telegram, "sendRichMessage", _hello}, 2_000

      assert_receive {:telegram, "setMessageReaction", %{"reaction" => [_eyes]}}, 2_000

      push(context, "message", message("lunch?", 200))
      push(context, "message", message("@helper_bot_2 hi", 201))
      push(context, "message", message("/help@other_bot", 202))

      push(
        context,
        "message",
        message("@helper_bot hi", 203, from: %{"id" => 7, "is_bot" => true})
      )

      no_text = message("", 204)
      push(context, "message", Map.delete(no_text, "text"))
      push(context, "edited_message", message("@helper_bot hi", 205))

      refute_receive {:telegram, "setMessageReaction", %{"reaction" => [_eyes]}}, 300
    end

    test "offers each agent to choose from, and says when there are none", context do
      push(context, "message", message("@helper_bot hi", 100))

      assert_receive {:telegram, "sendMessage", %{"text" => "No agent answers here yet." <> _}},
                     2_000

      define(context.owner, "acme/triage", channels: ["telegram"])
      define(context.owner, "acme/sales", channels: ["telegram"])
      answers([answer("Hello.")])
      push(context, "message", message("@helper_bot hi", 101))
      assert_receive {:telegram, "sendMessage", %{"text" => "Which agent" <> _} = shown}, 2_000

      rows = shown["reply_markup"]["inline_keyboard"]

      [sales] =
        for [%{"text" => "acme/sales", "callback_data" => data}] <- rows, do: data

      assert byte_size(sales) <= 64
      push(context, "callback_query", build_press(sales, 3))

      assert_receive {:telegram, "editMessageText", %{"text" => "👋 <b>acme/sales</b>" <> _}},
                     2_000

      push(context, "message", message("@helper_bot again", 102))
      assert_receive {:telegram, "sendRichMessage", _hello}, 2_000

      push(context, "callback_query", build_press("wardrik_room_agent:gone", 3))

      assert_receive {:telegram, "answerCallbackQuery",
                      %{"text" => "That agent isn't offered here anymore."}},
                     2_000
    end

    test "answers every message when asked, and stops answering", context do
      define(context.owner, "acme/triage", channels: ["telegram"], description: "Sorts <bugs>")
      answers([answer("Hello."), answer("Again.")])
      bind(context)
      assert_receive {:telegram, "sendRichMessage", _hello}, 2_000

      push(context, "callback_query", build_press("wardrik_room_answers:everything", 3))
      assert_receive {:telegram, "editMessageText", %{"text" => text}}, 2_000
      assert text =~ "make the bot an admin"
      assert text =~ "Sorts &lt;bugs&gt;"

      push(context, "message", message("unmentioned", 103))

      assert_receive {:telegram, "sendRichMessage",
                      %{"rich_message" => %{"markdown" => "Again."}}},
                     2_000

      push(context, "callback_query", build_press("wardrik_room_more:stop", 3))

      assert_receive {:telegram, "editMessageText", %{"text" => "No agent answers here now."}},
                     2_000

      push(context, "callback_query", build_press("wardrik_room_more:choose", 3))
      assert_receive {:telegram, "editMessageText", %{"text" => "Which agent" <> _}}, 2_000
    end

    test "says hello when a group adds the bot, and forgets the group that removes it", context do
      define(context.owner, "acme/triage", channels: ["telegram"])
      answers([answer("Hello.")])
      push(context, "my_chat_member", change("left", "member"))

      assert_receive {:telegram, "sendMessage", %{"chat_id" => @group, "text" => "👋 Hi!" <> _}},
                     2_000

      bind(context)
      assert_receive {:telegram, "sendRichMessage", _hello}, 2_000
      assert Wardrik.Chat.Rooms.get(context.workspace, @group)

      push(context, "my_chat_member", change("member", "administrator"))
      push(context, "my_chat_member", change("member", "kicked"))
      wait_until(fn -> Wardrik.Chat.Rooms.get(context.workspace, @group) == nil end)
    end
  end

  defp change(before, now),
    do: %{
      "chat" => %{"id" => -1007, "type" => "supergroup"},
      "from" => %{"id" => 3, "first_name" => "User 3"},
      "old_chat_member" => %{"status" => before},
      "new_chat_member" => %{"status" => now}
    }

  defp wait_until(check, left \\ 200) do
    if left > 0 and not check.() do
      wait()
      wait_until(check, left - 1)
    end

    assert check.()
  end

  describe "private chats" do
    @describetag telegram: @assistant

    setup context do
      define(context.owner, "acme/triage",
        channels: ["telegram"],
        tools: ["tools"],
        policy: "careful"
      )

      :ok
    end

    test "are one conversation, whose steps go away when the reply comes", context do
      answers([answer("Hi there."), answer("Still here.")])
      push(context, "message", private("hello", 200))

      assert_receive {:telegram, "sendMessage",
                      %{"chat_id" => "3", "text" => "⏳" <> _, "disable_notification" => true}},
                     2_000

      assert_receive {:telegram, "sendRichMessage", %{"chat_id" => "3"} = replied}, 2_000
      assert replied["rich_message"] == %{"markdown" => "Hi there."}
      refute Map.has_key?(replied, "reply_parameters")
      assert_receive {:telegram, "deleteMessage", %{"message_id" => 1_001}}, 2_000

      push(context, "message", private("again", 201))

      assert_receive {:telegram, "sendRichMessage",
                      %{"rich_message" => %{"markdown" => "Still here."}}},
                     2_000
    end

    test "records a rating, and refuses one from a stranger", context do
      answers([answer("Two cases.")])
      push(context, "message", private("hello", 200))
      assert_receive {:telegram, "sendRichMessage", replied}, 2_000
      [_good, "wardrik_feedback:negative:" <> _ = bad] = list_buttons(replied)

      push(context, "callback_query", build_press(bad, 9))

      assert_receive {:telegram, "answerCallbackQuery",
                      %{"text" => "Nobody here knows you yet.", "show_alert" => true}},
                     2_000

      push(context, "callback_query", build_press(bad, 3))
      assert_receive {:telegram, "answerCallbackQuery", %{"text" => "Thanks, noted."}}, 2_000
    end

    test "say that the bot reads only text", context do
      voice = private("", 200, voice: %{})
      push(context, "message", Map.delete(voice, "text"))
      assert_receive {:telegram, "sendMessage", %{"text" => "I can only read text."}}, 2_000
    end

    test "take the text under a photo", context do
      answers([answer("Nice.")])

      photo =
        "x"
        |> private(200, caption: "what's this?", photo: [%{}])
        |> Map.delete("text")

      push(context, "message", photo)
      assert_receive {:telegram, "sendRichMessage", _nice}, 2_000
    end

    test "say what the bot does, and stop the agent", context do
      push(context, "message", private("/start", 200))

      assert_receive {:telegram, "sendMessage", %{"chat_id" => "3", "text" => "👋 Hi! I" <> _}},
                     2_000

      push(context, "message", private("/stop", 201))
      assert_receive {:telegram, "sendMessage", %{"text" => "Nothing is running."}}, 2_000

      push(context, "message", message("/stop@helper_bot", 202))

      assert_receive {:telegram, "sendMessage",
                      %{"text" => "Reply to one of the agent's messages with /stop."}},
                     2_000
    end

    test "tell a stranger their user ID", context do
      push(context, "message", private("/start", 200, user: 9))
      assert_receive {:telegram, "sendMessage", %{"chat_id" => "9", "text" => text}}, 2_000
      assert text =~ "Nobody here knows you yet."
      assert text =~ "Your Telegram user ID is <code>9</code>."
    end

    test "say a run failed, and why", context do
      Mimic.stub(ReqLLM, :stream_text, fn _model, _messages, _opts -> {:error, :timeout} end)
      push(context, "message", private("hello", 200))

      assert_receive {:telegram, "sendMessage", %{"text" => "⚠️ It stopped with an error" <> _}},
                     3_000
    end

    @tag telegram: []
    test "say so where no agent answers them", context do
      push(context, "message", private("hello", 200))

      assert_receive {:telegram, "sendMessage",
                      %{"text" => "⚠️ " <> _, "reply_parameters" => %{"message_id" => 200}}},
                     2_000
    end
  end

  describe "waiting calls" do
    @describetag telegram: @assistant

    setup context do
      define(context.owner, "acme/triage",
        channels: ["telegram"],
        tools: ["tools"],
        policy: "careful"
      )

      answers([calling("call_1", "echo", %{"text" => "<hi>"}), answer("Done.")])
      push(context, "message", private("echo hi", 200))

      assert_receive {:telegram, "sendMessage", %{"text" => "Waiting" <> _} = asked}, 2_000
      %{asked: asked, chat: %{"id" => 3, "type" => "private"}}
    end

    test "are approved with a press, which shows who decided", context do
      assert context.asked["text"] =~ "approve <code>echo</code>"
      assert context.asked["text"] =~ ~s({"text":"&lt;hi&gt;"})
      [approve, deny | _notes] = list_buttons(context.asked)
      assert byte_size(approve) <= 64

      push(context, "callback_query", build_press(deny, 2, chat: context.chat))
      assert_receive {:telegram, "answerCallbackQuery", %{"text" => _refused}}, 2_000

      push(context, "callback_query", build_press(approve, 1, id: 1_003, chat: context.chat))

      assert_receive {:telegram, "editMessageText",
                      %{
                        "message_id" => 1_003,
                        "text" => decided,
                        "reply_markup" => %{"inline_keyboard" => []}
                      }},
                     2_000

      assert decided =~ ~s(Approved by <a href="tg://user?id=1">User 1</a>)

      assert_receive {:telegram, "sendRichMessage",
                      %{"rich_message" => %{"markdown" => "Done."}}},
                     2_000

      push(context, "callback_query", build_press(approve, 1, chat: context.chat))

      assert_receive {:telegram, "answerCallbackQuery",
                      %{"text" => "This call isn't waiting anymore."}},
                     2_000
    end

    test "take a note as a reply, from whoever was asked for it", context do
      [_approve, _deny, approve_note, _deny_note] = list_buttons(context.asked)

      push(context, "callback_query", build_press(approve_note, 1, id: 1_003, chat: context.chat))

      assert_receive {:telegram, "sendMessage",
                      %{"reply_markup" => %{"force_reply" => true}, "text" => question}},
                     2_000

      assert question =~ "reply to this message with a note, to approve the call."
      wait_until(fn -> kept?(context, "questions/3/1003") end)

      reply = [reply_to_message: %{"message_id" => 1_003}, chat: context.chat]
      push(context, "message", message("Not me", 201, [user: 2] ++ reply))
      refute_receive {:telegram, "deleteMessage", %{"message_id" => 1_003}}, 200

      push(context, "message", message("Go <ahead>", 202, [user: 1] ++ reply))
      assert_receive {:telegram, "deleteMessage", %{"message_id" => 1_003}}, 2_000

      assert_receive {:telegram, "editMessageText", %{"message_id" => 1_003, "text" => decided}},
                     2_000

      assert decided =~ "Approved by"
      assert decided =~ ": Go &lt;ahead&gt;"
      assert_receive {:telegram, "sendRichMessage", _done}, 2_000
    end
  end

  defp kept?(context, key),
    do: match?({:ok, _kept}, WardrikTelegram.Payloads.fetch(context.workspace, key))

  describe "notices" do
    defp notice(fields),
      do:
        struct!(
          Wardrik.Notice,
          [agent: "acme/digest", name: "digest", kind: :failed, at: DateTime.utc_now()] ++ fields
        )

    defp notify(context, room, notice) do
      {:ok, {WardrikTelegram, options}} =
        Wardrik.Operations.Channels.fetch(context.wardrik, "telegram")

      WardrikTelegram.notify(
        %Wardrik.Channel.Notification{workspace: "*", room: room, notice: notice},
        options
      )
    end

    test "are posted under the agent's name, as plain text when Telegram refuses it", context do
      finished = notice(kind: :finished, text: "Three things.")
      assert notify(context, "@updates", finished) == :ok

      assert_receive {:telegram, "sendRichMessage",
                      %{
                        "chat_id" => "@updates",
                        "rich_message" => %{"markdown" => "From **digest**\n\nThree things."}
                      }}

      assert notify(context, @group, notice(kind: :finished, text: "REFUSED")) == :ok
      assert_receive {:telegram, "sendMessage", %{"text" => "digest: It finished" <> _}}

      assert {:error, {:telegram, 400, "Bad Request: chat not found"}} =
               notify(context, "-404", notice(reason: "It timed out."))
    end

    test "send replies to the agent that posted them", context do
      define(context.owner, "acme/digest", channels: ["telegram"])
      answers([answer("Because.")])
      assert notify(context, "3", notice(reason: "It timed out.")) == :ok

      assert_receive {:telegram, "sendMessage",
                      %{"text" => "⚠️ <b>digest</b> stopped with an error: It timed out."}}

      push(
        context,
        "message",
        private("why?", 300, reply_to_message: %{"message_id" => 1_001})
      )

      assert_receive {:telegram, "sendRichMessage",
                      %{
                        "rich_message" => %{"markdown" => "Because."},
                        "reply_parameters" => %{"message_id" => 300}
                      }},
                     2_000
    end

    @tag notify: [targets: [ops: {Wardrik.Notify.Room, channel: "telegram", room: "-1007"}]]
    test "ask about a parked turn in a target's room", context do
      define(context.owner, "acme/triage", tools: ["tools"], policy: "careful", notify: "ops")
      answers([calling("call_1", "echo", %{"text" => "hi"}), answer("Done.")])
      {:ok, _message} = Wardrik.Agent.ask(context.owner, "acme/triage", content: "Echo hi")

      assert_receive {:telegram, "sendMessage",
                      %{"text" => "<code>acme/triage</code> is waiting for someone" <> _} = asked},
                     2_000

      [approve | _rest] = list_buttons(asked)
      push(context, "callback_query", build_press(approve, 1))
      assert_receive {:telegram, "editMessageText", %{"text" => decided}}, 2_000
      assert decided =~ "Approved by"
    end
  end
end
