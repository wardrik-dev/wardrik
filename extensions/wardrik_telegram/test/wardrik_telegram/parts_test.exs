defmodule WardrikTelegram.PartsTest do
  use ExUnit.Case, async: false
  use Mimic

  import WardrikTelegram.Test.Telegram

  alias Wardrik.Chat.Outbound
  alias Wardrik.Chat.Step
  alias Wardrik.Chat.Waiting
  alias WardrikTelegram.API
  alias WardrikTelegram.Payloads

  setup :set_mimic_global
  setup :start_wardrik

  @room "-1007"

  defp deliver(context, fields) do
    outbound =
      struct!(
        Outbound,
        [
          installation: %{workspace: "app"},
          agent: "acme/triage",
          conversation: "telegram.app.-1007.100",
          room: @room,
          thread: "100",
          run: nil,
          body: {:reply, "", []}
        ] ++ fields
      )

    WardrikTelegram.deliver(outbound, context.channel)
  end

  test "gives its options and how it takes updates" do
    assert NimbleOptions.validate([], WardrikTelegram.schema()) == {:ok, [req_options: []]}
    assert WardrikTelegram.describe([]) == {:ok, "asks Telegram for its updates"}

    assert WardrikTelegram.describe(signing_secret: "s") ==
             {:ok, "takes Telegram's updates from a relay over HTTP"}
  end

  test "says Telegram's errors in words" do
    assert API.describe_error({:status, 502}) == "HTTP status 502"
    assert API.describe_error(%RuntimeError{message: "down"}) == "down"
  end

  test "waits as long as Telegram asks before it tries again", _context do
    test = self()
    {:ok, tries} = Agent.start_link(fn -> 0 end)

    plug = fn conn ->
      send(test, :tried)

      case Agent.get_and_update(tries, &{&1, &1 + 1}) do
        0 ->
          conn
          |> Plug.Conn.put_status(429)
          |> Req.Test.json(%{
            ok: false,
            error_code: 429,
            description: "Too Many Requests",
            parameters: %{retry_after: 1}
          })

        _again ->
          Req.Test.json(conn, %{ok: true, result: true})
      end
    end

    started = System.monotonic_time(:millisecond)
    assert API.request("sendMessage", token: "1:t", req_options: [plug: plug]) == {:ok, true}
    assert System.monotonic_time(:millisecond) - started > 900
  end

  test "posts an empty reply, without feedback when it has no run", context do
    assert deliver(context, []) == :ok

    assert_receive {:telegram, "sendRichMessage",
                    %{
                      "rich_message" => %{"markdown" => "*It answered nothing.*"},
                      "reply_markup" => %{"inline_keyboard" => []},
                      "reply_parameters" => %{
                        "message_id" => 100,
                        "allow_sending_without_reply" => true
                      }
                    }}
  end

  test "posts a reply as plain text when Telegram refuses its Markdown", context do
    text = "REFUSED " <> String.duplicate("word ", 800)
    assert deliver(context, run: "r1", body: {:reply, text, []}) == :ok
    assert_receive {:telegram, "sendMessage", %{"text" => "REFUSED" <> _} = first}
    assert_receive {:telegram, "sendMessage", %{"text" => "word" <> _} = last}
    assert list_buttons(first) == []
    assert [_good, _bad] = list_buttons(last)
    refute Map.has_key?(first, "parse_mode")
  end

  test "splits a very long reply", context do
    assert deliver(context, body: {:reply, String.duplicate("word ", 7_000), []}) == :ok
    assert_receive {:telegram, "sendRichMessage", _first}
    assert_receive {:telegram, "sendRichMessage", _last}
  end

  test "says why it couldn't post", context do
    assert deliver(context, room: "-404", body: {:said, "Hi"}) ==
             {:error, {:telegram, 400, "Bad Request: chat not found"}}
  end

  test "shows steps in a private chat, and only that it's typing in a group", context do
    since = DateTime.add(DateTime.utc_now(), -30)

    steps = [
      %Step{id: "s1", title: "Search", status: :running, since: since, details: ""},
      %Step{id: "s2", title: "Read <it>", status: :done, since: since, details: "a\nb"}
    ]

    assert deliver(context, body: {:progress, steps}) == :ok
    assert_receive {:telegram, "sendChatAction", %{"chat_id" => @room, "action" => "typing"}}

    private = [room: "3", thread: "3", body: {:progress, steps}]
    assert {:ok, "1001"} = deliver(context, private)
    assert_receive {:telegram, "sendMessage", %{"text" => text}}
    assert text =~ "⏳ Search · "
    assert text =~ "✅ Read &lt;it&gt;\n<i>a b</i>"

    assert deliver(context, [progress: "4"] ++ private) == :ok

    assert {:error, {:telegram, 400, "Bad Request: message to edit not found"}} =
             deliver(context, [progress: "5"] ++ private)
  end

  test "doesn't show surfaces", context do
    assert deliver(context, body: {:surface, "s1", []}) ==
             {:skip, "because Telegram doesn't show surfaces"}
  end

  test "asks a suggested question when someone presses it, and drops the questions", context do
    define(context.owner, "acme/triage", channels: ["telegram"])
    answers([answer("Here it is.")])
    place = [room: @room, thread: "100"]
    :ok = Wardrik.Chat.Rooms.start(context.workspace, [agent: "acme/triage"] ++ place)
    assert deliver(context, run: "r1", prompts: ["Draft it"], body: {:reply, "Done.", []}) == :ok

    assert_receive {:telegram, "sendRichMessage",
                    %{"reply_markup" => %{"inline_keyboard" => [[question], feedback]}}}

    assert %{"text" => "Draft it", "callback_data" => data} = question
    push(context, "callback_query", build_press(data, 3, rows: [[question], feedback]))

    assert_receive {:telegram, "editMessageReplyMarkup",
                    %{"reply_markup" => %{"inline_keyboard" => [^feedback]}}},
                   2_000

    assert_receive {:telegram, "sendMessage", %{"text" => asked}}, 2_000
    assert asked == ~s(<a href="tg://user?id=3">User 3</a> asked: Draft it)

    assert_receive {:telegram, "sendRichMessage",
                    %{"rich_message" => %{"markdown" => "Here it is."}}},
                   2_000

    push(context, "callback_query", build_press("wardrik_prompt:gone", 3))

    assert_receive {:telegram, "answerCallbackQuery",
                    %{"text" => "That question isn't offered anymore."}},
                   2_000
  end

  test "asks for the phrase of a call that has one", context do
    call = %Waiting{
      agent: "acme/triage",
      conversation: "telegram.app.-1007.100",
      interrupt: %Wardrik.Interrupt{
        id: "call_1",
        reason: :tool_challenge,
        message: "Delete 4 contacts?",
        name: "delete",
        phrase: "DO IT!"
      }
    }

    assert deliver(context, body: {:waiting, [call]}) == :ok
    assert_receive {:telegram, "sendMessage", %{"text" => "Waiting" <> _} = shown}
    ["wardrik_approve_phrase:" <> _ = approve, _deny, _note] = list_buttons(shown)

    push(context, "callback_query", build_press(approve, 1))
    assert_receive {:telegram, "sendMessage", %{"text" => question}}, 2_000
    assert question =~ "with <code>DO IT!</code> to approve the call."
  end

  test "shows a call that waits on a sign-in, and warns of outside content", context do
    call = %Waiting{
      agent: "acme/triage",
      conversation: "telegram.app.-1007.100",
      interrupt: %Wardrik.Interrupt{
        id: "call_1",
        reason: :authorization,
        message: "Sign in to mail",
        name: "mail",
        labels: ["outside"]
      }
    }

    assert deliver(context, body: {:waiting, [call]}) == :ok
    assert_receive {:telegram, "sendMessage", %{"text" => text} = shown}
    assert text =~ "sign in for <code>mail</code>"
    assert text =~ "It has read content from outside"
    ["wardrik_link:" <> _ = link, "wardrik_deny:" <> _] = list_buttons(shown)

    push(context, "callback_query", build_press(link, 9))

    assert_receive {:telegram, "answerCallbackQuery", %{"text" => "Nobody here knows you yet."}},
                   2_000
  end

  test "gives a Sign in button to whoever pressed, and to nobody else", context do
    define(context.owner, "acme/triage", channels: ["telegram"])

    Mimic.stub(Wardrik.Agent, :authorization, fn _scope, call ->
      assert call == [agent: "acme/triage", interrupt: "call_1", conversation: "c1"]
      {:ok, struct!(Wardrik.Authorization, url: "https://sign.in", code: "AB-12")}
    end)

    key = Payloads.put(context.workspace, %{"g" => "acme/triage", "c" => "c1", "i" => "call_1"})

    press = build_press("wardrik_link:" <> key, 3)
    push(context, "callback_query", %{press | "id" => "q7"})

    assert_receive {:telegram, "sendMessage",
                    %{
                      "ephemeral_message_parameters" => %{"callback_query_id" => "q7"},
                      "text" => text
                    } = shown},
                   2_000

    refute Map.has_key?(shown, "chat_id")
    assert text =~ "Sign in with the code <code>AB-12</code>"
    assert list_buttons(shown) == ["https://sign.in"]
  end

  test "leaves alone presses it doesn't know", context do
    push(context, "callback_query", build_press("other_app", 3))
    push(context, "callback_query", build_press("wardrik_nokey", 3))
    push(context, "callback_query", build_press("wardrik_feedback:sideways", 3))
    pressed = build_press("x", 3)
    push(context, "callback_query", Map.delete(pressed, "data"))
    refute_receive {:telegram, "answerCallbackQuery", _params}, 200
  end
end
