defmodule WardrikDaemon.CLI.BrokerTest do
  use WardrikDaemon.CLICase, async: true

  alias WardrikDaemon.Test.Link

  @moduletag shutdown_timeout: 5_000

  @moduletag :capture_log

  setup :start_daemon

  @started %{
    "device_code" => "dc-1",
    "user_code" => "WXYZ-1234",
    "verification_uri" => "https://broker.example/link",
    "expires_in" => 600,
    "interval" => 0
  }

  defp approve(credentials) do
    %{
      "broker" => %{
        "url" => "http://127.0.0.1:1/credentials",
        "secret" => "whsec_linked",
        "credentials" => credentials
      }
    }
  end

  defp read_config(context) do
    {:ok, config} =
      context.env["WARDRIK_CONFIG_DIR"]
      |> Path.join("config.yaml")
      |> YamlElixir.read_from_file()

    config
  end

  test "links the deployment once someone approves, seals the secret and writes broker",
       context do
    url =
      Link.start([
        {200, @started},
        {400, %{"error" => "authorization_pending"}},
        {200, approve(["team-*", "github"])}
      ])

    assert {0, output} = wardrik(context, ["broker", "connect", url, "--name", "laptop"])
    assert output =~ "Open this link, sign in to the broker, and approve this deployment:"
    assert output =~ "https://broker.example/link"
    assert output =~ "Check that the page shows the code WXYZ-1234."
    assert output =~ "Sealed BROKER_SECRET."

    assert output =~
             "Linked to the broker at http://127.0.0.1:1/credentials. It answers team-*, github."

    refute output =~ "whsec_linked"
    assert_received {:link, %{"name" => "laptop"}}

    assert read_config(context)["broker"] == %{
             "url" => "http://127.0.0.1:1/credentials",
             "secret" => "${BROKER_SECRET}",
             "credentials" => ["team-*", "github"]
           }

    assert {0, secrets} = wardrik(context, ~w(vault ls))
    assert secrets =~ ~r/BROKER_SECRET\s+signing_secret/
  end

  test "asks before it replaces a broker, and replaces it with --yes", context do
    write(context, "config.yaml", """
    #{File.read!(Path.join(context.env["WARDRIK_CONFIG_DIR"], "config.yaml"))}
    broker: {url: "http://127.0.0.1:2/old", secret: old, credentials: [old]}
    """)

    message = failing(context, ~w(broker connect http://127.0.0.1:1/link))

    assert message =~
             "config.yaml already has a broker. To replace it without a terminal, give --yes"

    refute_received {:link, _body}

    url = Link.start([{200, @started}, {200, approve(["team-*"])}])

    assert {0, output} = wardrik(context, ["broker", "connect", url, "--yes"])
    assert output =~ "It answers team-*."
    assert read_config(context)["broker"]["credentials"] == ["team-*"]
  end

  test "says that nothing changed when the link is refused", context do
    url = Link.start([{200, @started}, {400, %{"error" => "access_denied"}}])

    assert failing(context, ["broker", "connect", url]) =~
             "The link was refused in the browser, so nothing changed."

    config = read_config(context)
    refute Map.has_key?(config, "broker")
  end
end
