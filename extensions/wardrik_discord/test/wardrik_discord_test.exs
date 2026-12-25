defmodule WardrikDiscordTest do
  use ExUnit.Case, async: false
  use Mimic

  import WardrikDiscord.Test.Discord

  setup :set_mimic_global
  setup :start_wardrik

  defp bind(context) do
    post(context, message("<@999> hi", "100"))
    assert_receive {:discord, "POST", "/channels/C1/messages", %{"content" => "👋" <> _}}, 1_000
  end

  test "checks the token it's given, and gives the link that adds the bot", context do
    req_options = [req_options: context.channel.options[:req_options]]

    assert {:ok,
            "posts as @helper; add it to a server at https://discord.com/oauth2/authorize?" <>
              query} =
             WardrikDiscord.check([token: "discord-test"] ++ req_options)

    assert %{
             "client_id" => "999",
             "scope" => "bot applications.commands",
             "permissions" => permissions
           } =
             URI.decode_query(query)

    bits = String.to_integer(permissions)
    assert Bitwise.band(bits, 2_048) == 2_048
  end

  test "refuses options it doesn't take", context do
    assert_raise NimbleOptions.ValidationError, fn ->
      WardrikDiscord.children(%{context.channel | options: [message_contents: false]})
    end
  end

  test "asks for the text of messages unless told not to", context do
    assert WardrikDiscord.Gateway.intents(context.channel) == 1 + 512 + 4_096 + 32_768

    assert WardrikDiscord.Gateway.intents(%{context.channel | options: [message_content: false]}) ==
             1 + 512 + 4_096
  end

  test "takes nothing over HTTP without a signing secret", context do
    request = %{path: "events", body: "{}", headers: %{}}
    assert %{status: 404} = WardrikDiscord.Relay.request(context.channel, request)
  end

  describe "rooms" do
    test "binds the one agent offered when someone mentions the bot, and answers", context do
      define(context.owner, "acme/triage", channels: ["discord"])
      answers([answer("Hello.")])
      post(context, message("<@999> hi", "100"))

      assert_receive {:discord, "POST", "/channels/C1/messages",
                      %{
                        "content" => "👋 **acme/triage** answers here now." <> _,
                        "message_reference" => %{"message_id" => "100"},
                        "components" => [%{"components" => buttons}]
                      }},
                     1_000

      assert "wardrik_room_answers:everything" in Enum.map(buttons, & &1["custom_id"])

      assert_receive {:discord, "PUT", "/channels/C1/messages/100/reactions/%F0%9F%91%80/@me", _},
                     1_000

      assert_receive {:discord, "POST", "/channels/C1/messages/100/threads",
                      %{"name" => "how much Barolo is left?"}},
                     1_000

      assert_receive {:discord, "POST", "/channels/100/messages", %{"content" => "Hello."}}, 1_000

      assert_receive {:discord, "PUT", "/channels/C1/messages/100/reactions/%E2%9C%85/@me", _},
                     1_000
    end

    test "takes a mention of the bot's role as a mention of the bot", context do
      define(context.owner, "acme/triage", channels: ["discord"])
      answers([answer("Hello.")])
      post(context, message("<@&R9> hi", "100", mention_roles: ["R9"]))

      assert_receive {:discord, "POST", "/channels/C1/messages",
                      %{"content" => "👋 **acme/triage** answers here now." <> _}},
                     1_000

      assert_receive {:discord, "POST", "/channels/100/messages", %{"content" => "Hello."}}, 1_000
    end

    test "ignores a mention of a role that isn't the bot's", context do
      define(context.owner, "acme/triage", channels: ["discord"])
      post(context, message("<@&R1> hi", "100", mention_roles: ["R1"]))

      refute_receive {:discord, "POST", "/channels/C1/messages", _}, 300
    end

    test "offers each agent to choose from, and says when there are none", context do
      post(context, message("<@999> hi", "100"))

      assert_receive {:discord, "POST", "/channels/C1/messages",
                      %{"content" => "No agent answers here yet." <> _}},
                     1_000

      define(context.owner, "acme/triage", channels: ["discord"])
      define(context.owner, "acme/sales", channels: ["discord"])
      answers([answer("Hello.")])
      post(context, message("<@999> hi", "101"))

      assert_receive {:discord, "POST", "/channels/C1/messages",
                      %{
                        "content" => "Which agent" <> _,
                        "components" => [%{"components" => [menu]}]
                      }},
                     1_000

      assert %{"type" => 3, "custom_id" => "wardrik_room_agent", "options" => options} = menu
      values = for option <- options, do: option["value"]
      assert Enum.sort(values) == ["acme/sales", "acme/triage"]

      press(context, build_press("wardrik_room_agent", "U3", data: %{"values" => ["acme/sales"]}))

      assert_receive {:discord, "POST", "/interactions/" <> _,
                      %{"type" => 7, "data" => %{"content" => "👋 **acme/sales**" <> _}}},
                     1_000

      post(context, message("<@999> again", "102"))
      assert_receive {:discord, "POST", "/channels/102/messages", %{"content" => "Hello."}}, 1_000
    end

    test "answers every message when asked, and stops answering", context do
      define(context.owner, "acme/triage", channels: ["discord"])
      answers([answer("Hello."), answer("Again.")])
      bind(context)
      assert_receive {:discord, "POST", "/channels/100/messages", %{"content" => "Hello."}}, 1_000

      press(context, build_press("wardrik_room_answers:everything", "U3"))

      assert_receive {:discord, "POST", "/interactions/" <> _,
                      %{"data" => %{"content" => content}}},
                     1_000

      assert content =~ "It answers every message here"

      post(context, message("unmentioned", "103"))
      assert_receive {:discord, "POST", "/channels/103/messages", %{"content" => "Again."}}, 1_000

      press(context, build_press("wardrik_room_more:stop", "U3"))

      assert_receive {:discord, "POST", "/interactions/" <> _,
                      %{"data" => %{"content" => "No agent answers here now."}}},
                     1_000

      post(context, message("unmentioned", "104"))
      refute_receive {:discord, "PUT", "/channels/C1/messages/104/reactions/" <> _, _}, 300
    end
  end

  describe "threads" do
    setup context do
      define(context.owner, "acme/triage",
        channels: ["discord"],
        tools: ["tools"],
        policy: "careful"
      )

      :ok
    end

    test "shows each step in one message, and puts feedback under the reply", context do
      answers([answer("Two cases.")])
      bind(context)

      assert_receive {:discord, "POST", "/channels/100/messages", %{"content" => "⏳" <> _}},
                     1_000

      assert_receive {:discord, "POST", "/channels/100/messages",
                      %{"content" => "Two cases.", "components" => [%{"components" => buttons}]}},
                     1_000

      [_good, "wardrik_feedback:negative:" <> _ = bad] = Enum.map(buttons, & &1["custom_id"])

      press(context, build_press(bad, "U9", channel: "100"))

      assert_receive {:discord, "POST", "/interactions/" <> _,
                      %{"type" => 4, "data" => %{"content" => "Nobody here knows you yet."}}},
                     1_000

      press(context, build_press(bad, "U3", channel: "100"))

      assert_receive {:discord, "POST", "/interactions/" <> _,
                      %{"type" => 4, "data" => %{"content" => "Thanks, noted.", "flags" => 64}}},
                     1_000
    end

    test "answers in a thread the gateway hasn't heard of", context do
      answers([answer("Hello."), answer("In the thread.")])
      bind(context)
      assert_receive {:discord, "POST", "/channels/100/messages", %{"content" => "Hello."}}, 1_000

      post(context, message("<@999> here?", "105", channel_id: "T8"))
      assert_receive {:discord, "GET", "/channels/T8", nil}, 1_000

      assert_receive {:discord, "POST", "/channels/T8/messages",
                      %{"content" => "In the thread."}},
                     1_000
    end

    test "asks about a call in its thread, and says who decided", context do
      answers([calling("call_1", "echo", %{"text" => "hi"}), answer("Done.")])
      bind(context)

      assert_receive {:discord, "POST", "/channels/100/messages",
                      %{
                        "content" => "Waiting for someone to approve `echo`." <> _ = content,
                        "components" => components
                      }},
                     1_000

      assert content =~ ~s({"text":"hi"})

      [
        "wardrik_approve:" <> _ = approve,
        "wardrik_deny:" <> _,
        "wardrik_approve_note:" <> _ = note,
        _
      ] =
        list_buttons(components)

      press(context, build_press(note, "U1", channel: "100"))

      assert_receive {:discord, "POST", "/interactions/" <> _,
                      %{"type" => 9, "data" => %{"custom_id" => ^approve}}},
                     1_000

      form =
        approve
        |> build_form("U1", "Go ahead")
        |> Map.put("channel_id", "100")
        |> Map.put("message", %{"content" => content})

      press(context, form)

      assert_receive {:discord, "POST", "/interactions/" <> _,
                      %{"type" => 7, "data" => %{"content" => decided, "components" => []}}},
                     1_000

      assert decided =~ "Approved `echo` by <@U1>: Go ahead"
      assert_receive {:discord, "POST", "/channels/100/messages", %{"content" => "Done."}}, 1_000

      press(context, build_press(approve, "U1", channel: "100"))

      assert_receive {:discord, "POST", "/interactions/" <> _,
                      %{"data" => %{"content" => "This call isn't waiting anymore."}}},
                     1_000
    end

    test "says a run failed, and why", context do
      Mimic.stub(ReqLLM, :stream_text, fn _model, _messages, _opts -> {:error, :timeout} end)
      bind(context)

      assert_receive {:discord, "POST", "/channels/100/messages",
                      %{"content" => "⚠️ It stopped with an error" <> _}},
                     2_000
    end

    test "leaves alone bots, the bot itself and empty messages", context do
      bind(context)

      post(context, message("<@999> hi", "206", author: %{"id" => "B2", "bot" => true}))
      post(context, message("<@999> hi", "207", author: %{"id" => "999"}))
      post(context, message("   ", "208"))
      post(context, message("<@999> hi", "209", type: 7))

      refute_receive {:discord, _method, "/channels/C1/messages/20" <> _, _}, 300
    end
  end

  describe "direct messages" do
    @describetag discord: [agents: {WardrikDiscord.Test.Assistant, agent: "acme/triage"}]

    setup context do
      define(context.owner, "acme/triage", channels: ["discord"])
      :ok
    end

    test "answers in the direct message itself, unmentioned", context do
      answers([answer("Hi there."), answer("Still here.")])
      post(context, direct("hello", "200"))

      assert_receive {:discord, "PUT", "/channels/D1/messages/200/reactions/" <> _, _}, 1_000

      assert_receive {:discord, "POST", "/channels/D1/messages", %{"content" => "Hi there."}},
                     1_000

      post(context, direct("again", "201"))

      assert_receive {:discord, "POST", "/channels/D1/messages", %{"content" => "Still here."}},
                     1_000

      refute_received {:discord, "POST", "/channels/D1/messages/" <> _, _}
    end

    @tag discord: [agents: nil]
    test "says so where no agent answers them", context do
      post(context, direct("hello", "200"))

      assert_receive {:discord, "POST", "/channels/D1/messages",
                      %{"content" => "⚠️ " <> _, "message_reference" => %{"message_id" => "200"}}},
                     1_000
    end
  end

  describe "notices" do
    test "posts what a turn answered in the channel named", context do
      define(context.owner, "acme/digest", notify: %{to: ["discord:#general"], on: ["finished"]})
      answers([answer("Three things happened.")])
      wardrik = Wardrik.Instance.fetch!(context.owner.wardrik)
      {:ok, pid} = Wardrik.Operations.Running.ensure_awake(wardrik, "acme/digest")
      :ok = WardrikCore.ask(pid, "Go", %{trigger: "digest"})

      assert_receive {:discord, "POST", "/channels/C1/messages",
                      %{"content" => "-# From `acme/digest`\nThree things happened."}},
                     1_000
    end

    test "sends a reply to a notice to the agent that posted it, in the notice's thread",
         context do
      define(context.owner, "acme/digest", channels: ["discord"])
      answers([answer("Because.")])

      notice = %Wardrik.Notice{
        agent: "acme/digest",
        name: "digest",
        kind: :failed,
        at: DateTime.utc_now(),
        reason: "It timed out."
      }

      notification = %Wardrik.Channel.Notification{
        workspace: "*",
        room: "#general",
        notice: notice
      }

      {:ok, {WardrikDiscord, options}} =
        Wardrik.Operations.Channels.fetch(context.wardrik, "discord")

      assert WardrikDiscord.notify(notification, options) == :ok

      assert_receive {:discord, "POST", "/channels/C1/messages",
                      %{"content" => "⚠️ **digest** stopped with an error: It timed out." <> _}}

      post(context, message("why?", "300", message_reference: %{"message_id" => "M1"}))
      assert_receive {:discord, "POST", "/channels/C1/messages/M1/threads", _}, 1_000

      assert_receive {:discord, "POST", "/channels/M1/messages", %{"content" => "Because."}},
                     1_000
    end

    test "pings what a notice's room names after the channel, and nothing else", context do
      notice = %Wardrik.Notice{
        agent: "acme/digest",
        kind: :finished,
        at: DateTime.utc_now(),
        text: "@everyone look"
      }

      {:ok, {WardrikDiscord, options}} =
        Wardrik.Operations.Channels.fetch(context.wardrik, "discord")

      notify = fn room ->
        WardrikDiscord.notify(
          %Wardrik.Channel.Notification{workspace: "*", room: room, notice: notice},
          options
        )
      end

      assert notify.("#general @here @oncall @123") == :ok

      assert_receive {:discord, "POST", "/channels/C1/messages",
                      %{
                        "content" => "@here <@&R1> <@123>\n-# From `acme/digest`\n@everyone look",
                        "allowed_mentions" => %{
                          "parse" => ["everyone"],
                          "roles" => ["R1"],
                          "users" => ["123"]
                        }
                      }}

      assert notify.("C1") == :ok

      assert_receive {:discord, "POST", "/channels/C1/messages",
                      %{"allowed_mentions" => %{"parse" => []}}}

      assert {:error, "the channel's server has no role @nobody"} = notify.("C1 @nobody")
      assert {:error, "@ops names a role, but the channel isn't in a server"} = notify.("D1 @ops")
      assert {:error, "ops isn't a mention" <> _} = notify.("C1 ops")
    end

    @tag notify: [targets: [ops: {Wardrik.Notify.Room, channel: "discord", room: "C1"}]]
    test "asks about a parked turn in a target's room", context do
      define(context.owner, "acme/triage", tools: ["tools"], policy: "careful", notify: "ops")
      answers([calling("call_1", "echo", %{"text" => "hi"}), answer("Done.")])
      {:ok, _message} = Wardrik.Agent.ask(context.owner, "acme/triage", content: "Echo hi")

      assert_receive {:discord, "POST", "/channels/C1/messages",
                      %{
                        "content" =>
                          "`acme/triage` is waiting for someone to approve `echo`." <> _,
                        "components" => components
                      }},
                     1_000

      [approve | _rest] = list_buttons(components)
      press(context, build_press(approve, "U1"))

      assert_receive {:discord, "POST", "/interactions/" <> _,
                      %{"data" => %{"content" => decided}}},
                     1_000

      assert decided =~ "Approved `echo` by <@U1>"
    end
  end
end
