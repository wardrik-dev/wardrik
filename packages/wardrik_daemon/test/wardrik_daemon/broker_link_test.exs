defmodule WardrikDaemon.BrokerLinkTest do
  use ExUnit.Case, async: true

  alias WardrikDaemon.BrokerLink
  alias WardrikDaemon.BrokerLink.Settings
  alias WardrikDaemon.Test.Link

  @started %{
    "device_code" => "dc-1",
    "user_code" => "WXYZ-1234",
    "verification_uri" => "https://broker.example/link",
    "verification_uri_complete" => "https://broker.example/link?code=WXYZ-1234",
    "expires_in" => 600,
    "interval" => 0
  }

  @approved %{
    "broker" => %{
      "url" => "https://broker.example/credentials",
      "secret" => "whsec_abc",
      "credentials" => ["team-*", "github"]
    }
  }

  test "starts a link that names the deployment, and opens the page that carries the code" do
    url = Link.start([{200, @started}])

    assert {:ok, %BrokerLink{device_code: "dc-1", user_code: "WXYZ-1234", interval: 0} = link} =
             BrokerLink.start(url, "laptop")

    assert link.link == "https://broker.example/link?code=WXYZ-1234"
    assert_received {:link, %{"name" => "laptop"}}
  end

  test "opens the plain page when the broker gives no page that carries the code" do
    started = Map.drop(@started, ["verification_uri_complete", "interval"])
    url = Link.start([{200, started}])

    assert {:ok, %BrokerLink{link: "https://broker.example/link", interval: 5}} =
             BrokerLink.start(url, "laptop")
  end

  test "waits while the link is pending, slows down when asked, and returns the settings" do
    url =
      Link.start([
        {200, @started},
        {400, %{"error" => "authorization_pending"}},
        {400, %{"error" => "slow_down"}},
        {200, @approved}
      ])

    {:ok, link} = BrokerLink.start(url, "laptop")
    assert {:wait, ^link} = BrokerLink.poll(link)
    assert {:wait, %BrokerLink{interval: 5}} = BrokerLink.poll(link)

    assert {:ok, %Settings{secret: "whsec_abc", credentials: ["team-*", "github"]}} =
             BrokerLink.poll(link)

    assert_received {:link, %{"device_code" => "dc-1"}}
  end

  test "polls until the person approves the link" do
    url =
      Link.start([
        {200, @started},
        {400, %{"error" => "authorization_pending"}},
        {200, @approved}
      ])

    {:ok, link} = BrokerLink.start(url, "laptop")

    assert {:ok, %Settings{url: "https://broker.example/credentials"}} = BrokerLink.await(link)
  end

  test "says when the link was refused, expired or answered without settings" do
    url =
      Link.start([
        {200, @started},
        {400, %{"error" => "access_denied"}},
        {400, %{"error" => "expired_token"}},
        {200, %{"broker" => %{"url" => "https://broker.example"}}},
        {500, %{}}
      ])

    {:ok, link} = BrokerLink.start(url, "laptop")
    assert {:error, "The link was refused in the browser" <> _rest} = BrokerLink.poll(link)
    assert {:error, "The link expired" <> _rest} = BrokerLink.poll(link)
    assert {:error, "The broker approved the link, but" <> _rest} = BrokerLink.poll(link)
    assert {:error, "The broker answered 500."} = BrokerLink.poll(link)
  end

  test "stops waiting once the link has expired" do
    link = %BrokerLink{
      url: "http://127.0.0.1:1/link",
      device_code: "dc-1",
      user_code: "WXYZ-1234",
      link: "https://broker.example/link",
      interval: 0,
      expires_at: System.monotonic_time(:second)
    }

    assert {:error, "The link expired" <> _rest} = BrokerLink.await(link)
  end
end
