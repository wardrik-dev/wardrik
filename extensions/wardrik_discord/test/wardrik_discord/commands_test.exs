defmodule WardrikDiscord.CommandsTest do
  use ExUnit.Case, async: false
  use Mimic

  import WardrikDiscord.Test.Discord

  alias WardrikDiscord.Commands
  alias WardrikDiscord.Onboarding
  alias WardrikDiscord.Payloads
  alias WardrikDiscord.Results

  setup :set_mimic_global
  setup :start_wardrik

  setup context do
    define(context.owner, "acme/triage", channels: ["discord"])
    {:ok, workspace} = WardrikDiscord.workspace(context.channel)
    %{workspace: workspace}
  end

  defp command(name, subcommand, options, user \\ "U3") do
    %{
      "id" => "I#{System.unique_integer([:positive])}",
      "application_id" => "999",
      "token" => "tok",
      "type" => 2,
      "guild_id" => "G1",
      "channel_id" => "C1",
      "member" => %{"user" => %{"id" => user, "username" => user}, "nick" => nil},
      "data" => %{
        "name" => name,
        "options" => [%{"type" => 1, "name" => subcommand, "options" => options}]
      }
    }
  end

  defp find_command(commands, name), do: Enum.find(commands, &(&1.name == name))

  test "offers each operation as a command Discord takes" do
    commands = Commands.list()

    assert Enum.count_until(commands, 101) <= 100
    assert %{name: "help"} = find_command(commands, "help")
    assert %{options: agents} = find_command(commands, "agents")
    assert Enum.any?(agents, &(&1.name == "list"))
    assert %{options: trigger} = find_command(commands, "agent-trigger")
    assert Enum.any?(trigger, &(&1.name == "set"))
    refute find_command(commands, "hook")

    for command <- commands, subcommand <- Map.get(command, :options, []) do
      assert command.name =~ ~r/\A[a-z0-9_-]{1,32}\z/
      assert String.length(subcommand.description) <= 100
      assert Enum.count_until(command.options, 26) <= 25
      assert Enum.count_until(subcommand.options, 26) <= 25
      required = Enum.map(subcommand.options, & &1.required)
      assert required == Enum.sort(required, :desc)
    end
  end

  test "registers the commands, and again only when they change", context do
    assert :ok = Commands.register(context.workspace, "A2")
    assert_receive {:discord, "PUT", "/applications/A2/commands", [_ | _]}, 1_000

    assert :ok = Commands.register(context.workspace, "A2")
    refute_receive {:discord, "PUT", "/applications/A2/commands", _commands}, 200
  end

  test "answers /help with what the bot does, to the member alone", context do
    press(context, %{command("help", "x", []) | "data" => %{"name" => "help"}})

    assert_receive {:discord, "POST", "/interactions/" <> _,
                    %{"type" => 4, "data" => %{"content" => "👋" <> _, "flags" => 64}}},
                   1_000
  end

  test "runs an operation as the member, and shows what it returned", context do
    press(
      context,
      command("agents", "list", [%{"name" => "agents", "value" => "acme/triage, x"}])
    )

    assert_receive {:discord, "POST", "/interactions/" <> _, %{"type" => 5}}, 1_000

    assert_receive {:discord, "PATCH", "/webhooks/999/tok/messages/@original",
                    %{"content" => content}},
                   1_000

    assert content =~ "**acme/triage**"

    press(context, command("agents", "list", [], "U9"))

    assert_receive {:discord, "PATCH", "/webhooks/999/tok/messages/@original",
                    %{"content" => "⚠️ Nobody here knows you yet."}},
                   1_000

    press(context, command("agents", "gone", []))

    assert_receive {:discord, "PATCH", "/webhooks/999/tok/messages/@original",
                    %{"content" => "⚠️ That command isn't offered anymore."}},
                   1_000

    press(context, command("agent", "read", [%{"name" => "agent", "value" => "acme/nobody"}]))

    assert_receive {:discord, "PATCH", "/webhooks/999/tok/messages/@original",
                    %{"content" => "⚠️ " <> _}},
                   1_000
  end

  test "reads JSON inputs, and passes on text that isn't JSON", context do
    policy = %{"name" => "policy", "value" => ~s({"ask": ["echo"]})}
    press(context, command("policies", "check", [policy]))

    assert_receive {:discord, "PATCH", "/webhooks/999/tok/messages/@original",
                    %{"content" => checked}},
                   1_000

    refute checked =~ "takes JSON"

    press(context, command("policies", "check", [%{"name" => "policy", "value" => "not json"}]))

    assert_receive {:discord, "PATCH", "/webhooks/999/tok/messages/@original",
                    %{"content" => "⚠️ " <> _}},
                   1_000
  end

  test "shows a result's list, fields, nested values and link" do
    assert %{content: "None.", components: []} = Results.message(%{"agents" => []})
    assert %{content: "Done."} = Results.message(%{})

    assert %{content: "**acme/triage** · status: idle"} =
             Results.message(%{"agents" => [%{"id" => "acme/triage", "status" => "idle"}]})

    agent = %{"id" => "agt_1", "display_name" => "Triage"}

    assert %{content: "**Triage** · id: agt\\_1 · status: idle"} =
             Results.message(%{"agents" => [Map.put(agent, "status", "idle")]})

    assert %{content: "agent: Triage (`agt_1`) · run: r1"} =
             Results.message(%{"interrupts" => [%{"agent" => agent, "run" => "r1"}]})

    assert %{content: content, components: [%{components: [%{url: "https://sign.in/x"}]}]} =
             Results.message(%{"url" => "https://sign.in/x", "code" => "AB-12", "n" => nil})

    assert content =~ "**code**: AB\\-12"
    assert content =~ "**n**: -"

    assert %{content: "**a**: `[1,2]`\n**b**: `{\"c\":true}`\n**c**: 3"} =
             Results.message(%{"a" => [1, 2], "b" => %{"c" => true}, "c" => 3})

    assert %{content: "1\n2"} = Results.message([1, 2])
    assert %{content: "true"} = Results.message(true)
  end

  test "welcomes a server it just joined, once", context do
    now = DateTime.utc_now()
    joined = DateTime.to_iso8601(now)

    assert :ok =
             Onboarding.welcome(context.workspace, %{
               "joined_at" => joined,
               "system_channel_id" => "C1"
             })

    assert_receive {:discord, "POST", "/channels/C1/messages", %{"content" => "👋 Hi!" <> _}}

    channels = [%{"id" => "V1", "type" => 2}, %{"id" => "D1", "type" => 0, "position" => 1}]

    assert :ok =
             Onboarding.welcome(context.workspace, %{
               "joined_at" => joined,
               "channels" => channels
             })

    assert_receive {:discord, "POST", "/channels/D1/messages", %{"content" => "👋 Hi!" <> _}}

    old =
      now
      |> DateTime.add(-3_600)
      |> DateTime.to_iso8601()

    assert :ok =
             Onboarding.welcome(context.workspace, %{
               "joined_at" => old,
               "system_channel_id" => "C1"
             })

    assert :ok = Onboarding.welcome(context.workspace, %{"system_channel_id" => "C1"})

    assert {:error, _reason} =
             Onboarding.welcome(context.workspace, %{
               "joined_at" => joined,
               "system_channel_id" => "X"
             })

    send(
      context.gateway,
      {:dispatch, "GUILD_CREATE",
       %{"id" => "G2", "joined_at" => joined, "system_channel_id" => "C1"}, 9}
    )

    assert_receive {:discord, "POST", "/channels/C1/messages", %{"content" => "👋 Hi!" <> _}},
                   1_000
  end

  test "gives a Sign in button, with the code for a device sign-in", context do
    key =
      Payloads.put(context.workspace, %{
        "g" => "acme/triage",
        "c" => "discord.app.C1.100",
        "i" => "call_1",
        "n" => "inbox"
      })

    Mimic.stub(Wardrik.Agent, :authorization, fn _scope, _call ->
      {:ok, %Wardrik.Authorization{url: "https://sign.in/x", code: "AB-12"}}
    end)

    press(context, build_press("wardrik_link:" <> key, "U3"))

    assert_receive {:discord, "POST", "/interactions/" <> _,
                    %{
                      "type" => 4,
                      "data" => %{
                        "content" => "Sign in with the code `AB-12`" <> _,
                        "components" => [%{"components" => [%{"url" => "https://sign.in/x"}]}]
                      }
                    }},
                   1_000

    Mimic.stub(Wardrik.Agent, :authorization, fn _scope, _call ->
      {:ok, %Wardrik.Authorization{url: "https://sign.in/x"}}
    end)

    press(context, build_press("wardrik_link:" <> key, "U3"))

    assert_receive {:discord, "POST", "/interactions/" <> _,
                    %{"data" => %{"content" => "Sign in, and the call goes on" <> _}}},
                   1_000
  end
end
