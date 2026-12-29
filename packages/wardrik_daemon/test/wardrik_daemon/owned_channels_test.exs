defmodule WardrikDaemon.OwnedChannelsTest do
  use ExUnit.Case, async: false

  import WardrikDaemon.Test

  alias Wardrik.Principal
  alias Wardrik.Vault.Secret
  alias WardrikDaemon.Client
  alias WardrikDaemon.Tokens

  setup context do
    context = dirs(context)
    port = free_port()

    write(context, "config.yaml", """
    org: payments
    orgs: {growth: {}}
    http: {port: #{port}}
    web: {enabled: false}
    defaults: {model: #{model()}}
    channels:
      slack: {type: slack, token: x, signing_secret: x}
    roles:
      keeper: {rules: [{verbs: [put, read, delete], kinds: [channel]}]}
    bindings:
      - {org: payments, role: keeper, subjects: [user:payments/@bo]}
    """)

    context = start_daemon(context)
    running = Wardrik.Instance.fetch!(context.wardrik)
    Map.merge(context, %{url: "http://127.0.0.1:#{port}", running: running})
  end

  defp client(context, subject) do
    {:ok, %{secret: secret}} =
      Tokens.create(context.daemon_store,
        name: "test",
        subject: subject,
        expires: DateTime.add(DateTime.utc_now(), 1, :hour)
      )

    %Client{url: context.url, secret: secret}
  end

  defp save(client, {owner, name}, input) do
    input =
      Map.merge(
        %{
          "owner" => owner,
          "name" => name,
          "type" => "slack",
          "token" => "SLACK_BOT_TOKEN",
          "signing_secret" => "SLACK_SIGNING_SECRET"
        },
        input
      )

    Client.run(client, "channels.put", input)
  end

  defp list(client, owner), do: Client.run(client, "channels.list", %{"owner" => owner})

  defp remove(client, {owner, name}),
    do: Client.run(client, "channels.remove", %{"owner" => owner, "name" => name})

  defp seal(context, {owner, name}, {value, kind}) do
    secret = %Secret{principal: %Principal{id: owner}, name: name, value: value}
    vault = Wardrik.vault(context.running)
    {:ok, _vsn} = Wardrik.Vault.put(vault, secret, kind: kind)
  end

  defp seal_slack(context, owner) do
    seal(context, {owner, "SLACK_BOT_TOKEN"}, {"xoxb-1", :api_key})
    seal(context, {owner, "SLACK_SIGNING_SECRET"}, {"first", :signing_secret})
  end

  defp verify(context, {name, secret}) do
    body = ~s({"type": "url_verification", "challenge": "c-1"})
    at = System.os_time(:second)

    Req.post!("#{context.url}/v1/channels/#{name}/events",
      body: body,
      headers: %{
        "content-type" => "application/json",
        "x-slack-request-timestamp" => Integer.to_string(at),
        "x-slack-signature" => WardrikSlack.HTTP.signature(secret, at, body)
      },
      retry: false
    )
  end

  test "an org saves a chat app, which answers at once with the org's secret as it is then",
       context do
    bo = client(context, "user:payments/@bo")
    seal_slack(context, "payments")

    assert {:ok, %{"name" => "support", "source" => "runtime", "agents" => []}} =
             save(bo, {"payments", "support"}, %{"domains" => %{"acme.com" => "payments"}})

    assert %{status: 200, body: "c-1"} = verify(context, {"support", "first"})
    assert %{status: 401} = verify(context, {"support", "wrong"})

    seal(context, {"payments", "SLACK_SIGNING_SECRET"}, {"second", :signing_secret})
    assert %{status: 200, body: "c-1"} = verify(context, {"support", "second"})

    assert {:ok, %{"channels" => [slack, support]}} = list(bo, "payments")
    assert %{"name" => "slack", "type" => "slack", "source" => "config"} = slack
    refute Map.has_key?(slack, "token")
    assert %{"name" => "support", "token" => "SLACK_BOT_TOKEN"} = support

    assert {:ok, %{"name" => "support"}} = remove(bo, {"payments", "support"})
    assert %{status: 404} = verify(context, {"support", "second"})
    assert {:error, "not_found", _message} = remove(bo, {"payments", "support"})
  end

  test "refuses a chat app the owner can't keep", context do
    admin = client(context, "user:admin")
    seal_slack(context, "payments")
    seal_slack(context, "growth")

    assert {:error, "invalid_request", message} =
             save(admin, {"growth", "help"}, %{"app_token" => "NONE"})

    assert message == "growth holds no secret NONE sealed as api_key, for app_token."

    assert {:error, "invalid_request", message} = save(admin, {"payments/@ana", "help"}, %{})
    assert message == "A channel belongs to an org or the deployment, not payments/@ana."

    assert {:error, "invalid_request", message} =
             save(admin, {"growth", "help"}, %{"domains" => %{"acme.com" => "payments"}})

    assert message ==
             "An org's channel maps members only to that org, and growth's maps some to payments."

    assert {:error, "invalid_request", message} =
             save(admin, {"growth", "help"}, %{"member_groups" => ["team"]})

    assert message ==
             "An org's channel can't put its members in groups, and growth's does. Remove member_groups, " <>
               "and give each member's user a role under bindings in config.yaml."

    assert {:error, "conflict", message} = save(admin, {"payments", "slack"}, %{})
    assert message =~ "the deployment's configuration has a channel named slack"

    assert {:ok, _saved} = save(admin, {"payments", "help"}, %{})
    assert {:error, "conflict", message} = save(admin, {"growth", "help"}, %{})
    assert message =~ "payments has a channel named help"

    assert {:error, "invalid_request", message} = remove(admin, {"deployment", "slack"})

    assert message ==
             "slack comes from config.yaml. To remove it, delete it from the file and restart."
  end

  test "the deployment's chat app serves every org, and maps members to any", context do
    admin = client(context, "user:admin")
    seal_slack(context, "deployment")

    assert {:ok, %{"owner" => "deployment"}} =
             save(admin, {"deployment", "shared"}, %{
               "domains" => %{"growth.com" => "growth"},
               "member_groups" => ["team"]
             })

    assert {:ok, {WardrikSlack, opts}} = Wardrik.Channels.fetch(context.wardrik, "shared")
    assert opts[:owner] == "*"
    assert {WardrikDaemon.ChannelMembers, identities} = opts[:identities]
    assert identities[:member_groups] == ["team"]
    assert opts[:signing_secret] == "first"
  end

  test "an agent that lists a chat app keeps it from being removed", context do
    admin = client(context, "user:admin")
    seal_slack(context, "payments")
    {:ok, _saved} = save(admin, {"payments", "support"}, %{})

    input = %{
      "owner" => "payments",
      "name" => "helper",
      "model" => model(),
      "channels" => ["support"]
    }

    {:ok, %{"id" => id}} = Client.run(admin, "agents.create", input)

    assert {:ok, %{"channels" => [_slack, %{"agents" => [%{"id" => ^id}]}]}} =
             list(admin, "payments")

    assert {:error, "conflict", message} = remove(admin, {"payments", "support"})

    assert message ==
             "These agents list support in their channels: helper. Remove it from them first."

    {:ok, _forgotten} = Client.run(admin, "agent.forget", %{"agent" => id})
    assert {:ok, _removed} = remove(admin, {"payments", "support"})
  end

  test "a saved chat app starts again when Wardrik's added channels restart", context do
    admin = client(context, "user:admin")
    seal_slack(context, "payments")
    {:ok, _saved} = save(admin, {"payments", "support"}, %{})

    slots =
      context.wardrik
      |> Module.concat(ChannelSlots)
      |> Process.whereis()

    ref = Process.monitor(slots)
    Process.exit(slots, :kill)
    assert_receive {:DOWN, ^ref, :process, ^slots, :killed}

    assert {:ok, {WardrikSlack, _opts}} = wait_for_channel(context, "support")
    assert %{status: 200, body: "c-1"} = verify(context, {"support", "first"})
  end

  test "a role decides who saves an org's chat apps, and no one sees another org's", context do
    seal_slack(context, "payments")
    ana = client(context, "user:payments/@ana")
    bo = client(context, "user:payments/@bo")

    assert {:error, "not_found", _message} = save(ana, {"payments", "support"}, %{})
    assert {:error, "not_found", _message} = list(ana, "payments")
    assert {:error, "not_found", _message} = list(bo, "growth")
    assert {:ok, _saved} = save(bo, {"payments", "support"}, %{})
  end

  defp wait_for_channel(context, name) do
    _state =
      context.wardrik
      |> Module.concat(Followers)
      |> :sys.get_state()

    Wardrik.Channels.fetch(context.wardrik, name)
  end
end
