defmodule Wardrik.Triggers.WebhookTest do
  use ExUnit.Case, async: true

  alias Wardrik.Triggers.Webhook
  alias Wardrik.Triggers.Webhook.Hmac

  @now ~U[2026-10-22 09:00:00Z]

  defp request(headers, body \\ "{}", path_secret \\ nil),
    do: %{headers: headers, body: body, path_secret: path_secret}

  defp sign(id, at, body) do
    mac = :crypto.mac(:hmac, :sha256, "key", "#{id}.#{at}.#{body}")
    signature = Base.encode64(mac)

    %{
      "webhook-id" => id,
      "webhook-timestamp" => "#{at}",
      "webhook-signature" => "v0,x v1,#{signature}"
    }
  end

  test "takes the shared secret as a bearer token, or at the end of the path" do
    shared = [verify: :shared, secret: "s3cret", now: @now]

    request = request(%{"authorization" => "Bearer s3cret"})
    assert :ok = Webhook.verify(request, shared)

    request = request(%{}, "{}", "s3cret")
    assert :ok = Webhook.verify(request, shared)

    request = request(%{"authorization" => "Bearer nope"})
    assert {:error, "it doesn't present the secret"} = Webhook.verify(request, shared)

    request = request(%{})
    assert {:error, _why} = Webhook.verify(request, shared)
  end

  test "checks a Standard Webhooks signature, and how old it is" do
    secret = "whsec_" <> Base.encode64("key")
    at = DateTime.to_unix(@now)
    standard = [verify: :standard, secret: secret, now: @now]

    fresh = sign("msg_1", at, "{}")
    stale = sign("msg_1", at - 600, "{}")

    request = request(fresh)
    assert :ok = Webhook.verify(request, standard)

    request = request(fresh, "{\"x\":1}")
    assert {:error, "its signature doesn't match"} = Webhook.verify(request, standard)

    request = request(stale)
    assert {:error, "it was signed too long ago"} = Webhook.verify(request, standard)

    request = request(%{})
    assert {:error, "it has no webhook-id header"} = Webhook.verify(request, standard)

    headers = %{sign("msg_1", at, "{}") | "webhook-timestamp" => "soon"}

    request = request(headers)
    assert {:error, "its webhook-timestamp isn't a time"} = Webhook.verify(request, standard)
  end

  test "signs with each secret it's given, so that either one verifies" do
    new = "whsec_" <> Base.encode64("new key")
    old = "whsec_" <> Base.encode64("old key")

    headers =
      [new, old]
      |> Webhook.sign("{}", now: @now)
      |> Map.new()

    assert headers["webhook-timestamp"] == "#{DateTime.to_unix(@now)}"
    assert [_new, _old] = String.split(headers["webhook-signature"], " ")

    signed = request(headers)

    for secret <- [new, old] do
      assert :ok = Webhook.verify(signed, verify: :standard, secret: secret, now: @now)
    end

    other = "whsec_" <> Base.encode64("other key")
    refused = Webhook.verify(signed, verify: :standard, secret: other, now: @now)
    assert refused == {:error, "its signature doesn't match"}

    again =
      [new]
      |> Webhook.sign("{}", now: @now)
      |> Map.new()

    assert again["webhook-id"] != headers["webhook-id"]
    signed_again = request(again)
    assert :ok = Webhook.verify(signed_again, verify: :standard, secret: new, now: @now)
  end

  test "checks an HMAC of the body in the header it names, after the prefix" do
    body = ~s({"action":"created"})
    mac = :crypto.mac(:hmac, :sha256, "s3cret", body)
    hex = Base.encode16(mac, case: :lower)
    bare = [verify: %Hmac{header: "Sentry-Hook-Signature"}, secret: "s3cret", now: @now]

    prefixed = [
      verify: %Hmac{header: "X-Hub-Signature-256", prefix: "sha256="},
      secret: "s3cret",
      now: @now
    ]

    request = request(%{"sentry-hook-signature" => hex}, body)
    assert :ok = Webhook.verify(request, bare)

    request = request(%{"x-hub-signature-256" => "sha256=" <> hex}, body)
    assert :ok = Webhook.verify(request, prefixed)

    request = request(%{"x-hub-signature-256" => hex}, body)
    assert {:error, "its signature doesn't match"} = Webhook.verify(request, prefixed)

    request = request(%{"sentry-hook-signature" => hex}, ~s({"action":"resolved"}))
    assert {:error, "its signature doesn't match"} = Webhook.verify(request, bare)

    request = request(%{}, body)
    assert {:error, "it has no sentry-hook-signature header"} = Webhook.verify(request, bare)
  end

  test "names a request by its idempotency key, its webhook id, or its body" do
    request = request(%{"idempotency-key" => "k", "webhook-id" => "w"})
    assert Webhook.id(request) == "k"
    request = request(%{"webhook-id" => "w"})
    assert Webhook.id(request) == "w"

    request = request(%{}, "{}")

    hash = :crypto.hash(:sha256, "{}")
    assert Webhook.id(request) == Base.encode16(hash, case: :lower)
  end

  test "writes the body under the prompt, its first 32,768 characters" do
    prompt = Webhook.prompt("Triage it.", request(%{}, String.duplicate("a", 40_000)))
    assert String.length(prompt) == String.length("Triage it.\n\n") + 32_768
  end
end
