defmodule WardrikDiscord.PartsTest do
  use ExUnit.Case, async: false
  use Mimic

  import WardrikDiscord.Test.Discord

  alias Wardrik.Chat.Outbound
  alias Wardrik.Chat.Step
  alias WardrikDiscord.API
  alias WardrikDiscord.Interaction

  setup :set_mimic_global
  setup :start_wardrik

  setup context do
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
        thread: "T9",
        run: nil,
        body: {:reply, "", []}
      ] ++ fields
    )
  end

  defp deliver(context, fields) do
    fields
    |> outbound()
    |> WardrikDiscord.deliver(context.channel)
  end

  test "gives its options and how it takes events" do
    assert {:ok, options} = NimbleOptions.validate([], WardrikDiscord.schema())
    assert Enum.sort(options) == [message_content: true, req_options: []]

    assert WardrikDiscord.describe([]) == {:ok, "takes Discord's events over its gateway"}
  end

  test "says why Discord refused a token", context do
    req_options = [req_options: context.channel.options[:req_options]]

    assert WardrikDiscord.check([token: "refused"] ++ req_options) ==
             {:error, "Discord refused its token: 401: Unauthorized (0)"}
  end

  test "says Discord's errors in words" do
    assert API.describe_error({:status, 502}) == "HTTP status 502"
    assert API.describe_error(%RuntimeError{message: "down"}) == "down"
  end

  test "posts an empty reply, without feedback when it has no run", context do
    assert deliver(context, []) == :ok

    assert_receive {:discord, "POST", "/channels/T9/messages",
                    %{"content" => "*It answered nothing.*", "components" => []}}
  end

  test "names a thread for its conversation when it can't read the first message", context do
    assert deliver(context, thread: "lost", body: {:said, "Hi"}) ==
             :ok

    assert_receive {:discord, "POST", "/channels/C1/messages/lost/threads",
                    %{"name" => "Conversation"}}
  end

  test "says why it couldn't post", context do
    assert {:error, {:discord, 10_003, "Unknown Channel"}} =
             deliver(context, room: "C9", thread: nil)
  end

  test "edits a run's steps in place, and posts them again when the message is gone", context do
    since = DateTime.add(DateTime.utc_now(), -30)
    steps = [%Step{id: "s1", title: "Search", status: :running, since: since, details: ""}]

    assert deliver(context, progress: "M5", body: {:progress, steps}) ==
             :ok

    assert_receive {:discord, "PATCH", "/channels/T9/messages/M5", %{"content" => content}}
    assert content =~ "⏳ Search · "

    assert {:ok, "M" <> _} =
             deliver(context, progress: "gone", body: {:progress, steps})

    assert {:error, {:status, 500}} =
             deliver(context, progress: "broken", body: {:progress, steps})
  end

  test "reads who pressed a button in a direct message, and a form's older shape" do
    pressed = %{"user" => %{"id" => "U3", "username" => "ana", "global_name" => "Ana"}}
    assert %{id: "U3", name: "Ana"} = Interaction.member(pressed)

    older = %{
      "data" => %{
        "components" => [
          %{"type" => 1, "components" => [%{"custom_id" => "note", "value" => " Fine "}]},
          %{"type" => 1, "components" => [%{"custom_id" => "other", "value" => ""}]},
          %{"type" => 10}
        ]
      }
    }

    assert Interaction.read_input(older, "note") == "Fine"
    assert Interaction.read_input(older, "other") == nil
    assert Interaction.read_input(%{}, "note") == nil
  end

  test "lays out a call waiting on a sign-in, and one that read content from outside", context do
    signin = %Wardrik.Chat.Waiting{
      agent: "acme/triage",
      conversation: "discord.app.C1.100",
      interrupt: %{
        id: "call_2",
        reason: :authorization,
        name: "mail",
        message: "Sign in",
        labels: []
      }
    }

    outside = %Wardrik.Chat.Waiting{
      agent: "acme/triage",
      conversation: "discord.app.C1.100",
      interrupt: %{
        id: "call_3",
        reason: :policy,
        name: "send",
        message: "Send?",
        labels: ["outside"]
      }
    }

    assert WardrikDiscord.Waiting.describe_asks([signin, outside]) ==
             "sign in for `mail` and approve `send`"

    [first, second] =
      WardrikDiscord.Waiting.messages(context.workspace, [signin, outside], heading: "Hi")

    %{"components" => components} =
      first
      |> JSON.encode!()
      |> JSON.decode!()

    assert ["wardrik_link:" <> _, "wardrik_deny:" <> _] = list_buttons(components)
    assert second.content =~ "read content from outside"
  end

  test "names a finished notice's agent by name, with its ID", context do
    notice = %Wardrik.Notice{
      agent: "acme/digest",
      name: "digest",
      kind: :finished,
      at: DateTime.utc_now(),
      text: "Done."
    }

    assert [%{content: "-# From **digest** · `acme/digest`\nDone."}] =
             WardrikDiscord.Notices.messages(context.workspace, notice)
  end

  test "offers an agent with its description", context do
    define(context.owner, "acme/triage", channels: ["discord"], description: "Sorts *requests*")
    define(context.owner, "acme/sales", channels: ["discord"])
    post(context, message("<@999> hi", "100"))

    assert_receive {:discord, "POST", "/channels/C1/messages", %{"content" => content}}, 1_000
    assert content =~ "- **acme/triage**: Sorts \\*requests\\*"

    press(context, build_press("wardrik_room_answers:mentions", "U3"))

    assert_receive {:discord, "POST", "/interactions/" <> _,
                    %{"data" => %{"content" => "Which agent" <> _}}},
                   1_000
  end
end
