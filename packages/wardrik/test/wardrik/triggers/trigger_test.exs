defmodule Wardrik.Triggers.TriggerTest do
  use ExUnit.Case, async: true

  alias Wardrik.Triggers.Feed
  alias Wardrik.Triggers.Polled
  alias Wardrik.Triggers.Trigger
  alias Wardrik.Triggers.Webhook.Hmac

  test "reads a trigger on a clock, with what it leaves out" do
    assert {:ok,
            %Trigger{
              name: "trigger-2",
              every: "0 9 * * *",
              clock: {:cron, _expression},
              timezone: "Etc/UTC",
              overlap: :skip,
              missed: :run_once,
              jitter: 0,
              polled: nil
            } = trigger} = Trigger.decode(%{"every" => "0 9 * * *", "prompt" => "Go."}, index: 2)

    assert Trigger.encode(trigger) == %{
             "name" => "trigger-2",
             "every" => "0 9 * * *",
             "prompt" => "Go.",
             "overlap" => "skip",
             "missed" => "run_once"
           }
  end

  test "reads a trigger without a timezone in the zone it's given, and keeps its own" do
    fields = %{"every" => "0 9 * * *", "prompt" => "Go."}

    assert {:ok, %Trigger{timezone: "America/Los_Angeles"}} =
             Trigger.decode(fields, timezone: "America/Los_Angeles")

    assert {:ok, %Trigger{timezone: "Europe/Berlin"}} =
             fields
             |> Map.put("timezone", "Europe/Berlin")
             |> Trigger.decode(timezone: "America/Los_Angeles")
  end

  test "reads a feed, a webhook, and what each sets" do
    assert {:ok,
            %Trigger{
              polled: %Polled{source: {Feed, []}, settings: ["https://a.test/rss"]},
              jitter: 30,
              timezone: "Europe/Berlin"
            } = feed} =
             Trigger.decode(%{
               "name" => "rivals",
               "every" => "6h",
               "feed" => "https://a.test/rss",
               "jitter" => 30,
               "timezone" => "Europe/Berlin",
               "prompt" => "What changed?"
             })

    assert %{"feed" => ["https://a.test/rss"], "jitter" => 30, "timezone" => "Europe/Berlin"} =
             Trigger.encode(feed)

    assert {:ok,
            %Trigger{
              clock: nil,
              overlap: :queue,
              webhook: %{secret: "${HOOK}", verify: :standard}
            } = hook} =
             Trigger.decode(%{
               "name" => "issues",
               "webhook" => %{"secret" => "${HOOK}", "verify" => "standard"},
               "prompt" => "Triage it."
             })

    assert %{"webhook" => %{"secret" => "${HOOK}", "verify" => "standard"}} = Trigger.encode(hook)

    assert {:ok, %Trigger{prompt: nil, prompt_file: "HEARTBEAT.md"}} =
             Trigger.decode(%{"every" => "30m", "prompt_file" => "HEARTBEAT.md"})
  end

  test "reads a webhook that checks an HMAC in a header, with or without a prefix" do
    assert {:ok,
            %Trigger{webhook: %{verify: %Hmac{header: "Sentry-Hook-Signature", prefix: ""}}} =
              bare} =
             Trigger.decode(%{
               "webhook" => %{
                 "secret" => "${HOOK}",
                 "verify" => "hmac",
                 "header" => "Sentry-Hook-Signature"
               },
               "prompt" => "Fix it."
             })

    assert %{"webhook" => %{"verify" => "hmac", "header" => "Sentry-Hook-Signature"} = encoded} =
             Trigger.encode(bare)

    refute Map.has_key?(encoded, "prefix")

    github = %{
      "secret" => "${HOOK}",
      "verify" => "hmac",
      "header" => "X-Hub-Signature-256",
      "prefix" => "sha256="
    }

    assert {:ok, %Trigger{webhook: %{verify: %Hmac{prefix: "sha256="}}} = prefixed} =
             Trigger.decode(%{"webhook" => github, "prompt" => "Fix it."})

    assert %{"webhook" => ^github} = Trigger.encode(prefixed)

    assert {:error, "a webhook with verify hmac names the header that holds the signature"} =
             Trigger.decode(%{
               "webhook" => %{"secret" => "${HOOK}", "verify" => "hmac"},
               "prompt" => "Go."
             })

    assert {:error, "a webhook's prefix is text, such as sha256="} =
             Trigger.decode(%{
               "webhook" => %{
                 "secret" => "${HOOK}",
                 "verify" => "hmac",
                 "header" => "X",
                 "prefix" => 1
               },
               "prompt" => "Go."
             })
  end

  test "reads a webhook's when as an expression on event, and says what doesn't read" do
    decode = fn match ->
      Trigger.decode(%{"webhook" => %{"secret" => "${HOOK}", "when" => match}, "prompt" => "Go."})
    end

    assert {:ok, %Trigger{webhook: %{when: %Wardrik.Expression{}}} = opened} =
             decode.("${{ event.action == 'opened' }}")

    assert %{"webhook" => %{"when" => "event.action == 'opened'"}} = Trigger.encode(opened)

    assert {:ok, plain} =
             Trigger.decode(%{"webhook" => %{"secret" => "${HOOK}"}, "prompt" => "Go."})

    refute Map.has_key?(Trigger.encode(plain)["webhook"], "when")

    assert {:error,
            "a webhook's when doesn't read: action isn't a context. The contexts here are event"} =
             decode.("action")

    assert {:error, "a webhook's when is an expression given as text"} =
             decode.(%{"action" => "opened"})
  end

  test "shows how to write a webhook's when that's still conditions as a policy writes them" do
    decode = fn match ->
      Trigger.decode(%{"webhook" => %{"secret" => "${HOOK}", "when" => match}, "prompt" => "Go."})
    end

    assert {:error,
            ~s(a webhook's when is an expression on event. Write this one as "event.action == 'opened'")} =
             decode.("action = opened")

    assert {:error, "a webhook's when is an expression on event. Write this one as " <> written} =
             decode.(["action = opened, pull_request.draft = false", "action = closed"])

    assert written ==
             ~s("\(event.action == 'opened' && event.pull_request.draft == 'false'\) || event.action == 'closed'")
  end

  test "reads a single time, which queues by default and keeps its time as given" do
    fields = %{"at" => "2026-11-17T09:00", "timezone" => "America/Los_Angeles", "prompt" => "Go."}

    assert {:ok, %Trigger{at: "2026-11-17T09:00", overlap: :queue} = trigger} =
             Trigger.decode(fields)

    assert %{"at" => "2026-11-17T09:00", "timezone" => "America/Los_Angeles"} =
             Trigger.encode(trigger)
  end

  test "keeps the conversation it asks in, and says when that isn't one" do
    fields = %{"at" => "2026-11-17T09:00", "prompt" => "Go.", "ask_in" => "C1"}

    assert {:ok, %Trigger{ask_in: "C1"} = trigger} = Trigger.decode(fields)
    assert %{"ask_in" => "C1"} = Trigger.encode(trigger)

    own = Map.delete(fields, "ask_in")
    assert {:ok, %Trigger{ask_in: nil} = trigger} = Trigger.decode(own)
    encoded = Trigger.encode(trigger)
    refute Map.has_key?(encoded, "ask_in")

    assert {:error, "ask_in is a conversation's ID given as text"} =
             Trigger.decode(%{fields | "ask_in" => 7})
  end

  test "keeps whether each run starts with no history, and refuses that with ask_in" do
    fields = %{"every" => "30m", "prompt" => "Go.", "history" => "clear"}

    assert {:ok, %Trigger{history: :clear} = trigger} = Trigger.decode(fields)
    assert %{"history" => "clear"} = Trigger.encode(trigger)

    kept = Map.delete(fields, "history")
    assert {:ok, %Trigger{history: :keep} = trigger} = Trigger.decode(kept)

    encoded = Trigger.encode(trigger)
    refute Map.has_key?(encoded, "history")

    assert {:error, "history is one of clear, keep"} =
             Trigger.decode(%{fields | "history" => "none"})

    assert {:error,
            "a trigger with history clear asks each run in a new conversation, so it has no ask_in"} =
             fields
             |> Map.put("ask_in", "C1")
             |> Trigger.decode()
  end

  test "keeps how many failed runs in a row pause it, and says when that isn't a count" do
    fields = %{"every" => "1h", "prompt" => "Go.", "max_failures" => 3}

    assert {:ok, %Trigger{max_failures: 3} = trigger} = Trigger.decode(fields)
    assert %{"max_failures" => 3} = Trigger.encode(trigger)

    unset = Map.delete(fields, "max_failures")
    assert {:ok, %Trigger{max_failures: nil}} = Trigger.decode(unset)

    for count <- [0, -1, 1.5, "3"] do
      assert {:error, "max_failures is a whole number, 1 or more"} =
               Trigger.decode(%{fields | "max_failures" => count})
    end
  end

  test "says what's wrong with a single time" do
    at = %{"at" => "2026-11-17T09:00", "prompt" => "Go."}

    fields = Map.put(at, "every", "1d")
    assert {:error, "a trigger has one of every, at or a webhook"} = Trigger.decode(fields)

    fields = Map.put(%{at | "at" => "2026-11-17T17:00:00Z"}, "timezone", "Etc/UTC")
    assert {:error, "at has an offset, so it takes no timezone"} = Trigger.decode(fields)

    fields = Map.put(at, "feed", "https://example.com/feed.xml")
    assert {:error, "a trigger with at has no feed"} = Trigger.decode(fields)

    assert {:error, "\"soon\" is not a time" <> _} = Trigger.decode(%{at | "at" => "soon"})
  end

  test "says what's wrong with a trigger it can't read" do
    base = %{"every" => "1h", "prompt" => "Go."}

    fields = Map.put(base, "colour", "blue")
    assert {:error, "colour is not a setting of a trigger"} = Trigger.decode(fields)

    assert {:error, "a trigger has every, at, or a webhook"} =
             Trigger.decode(%{"prompt" => "Go."})

    fields = Map.put(base, "webhook", %{"secret" => "${S}"})
    assert {:error, "a trigger has one of every, at or a webhook"} = Trigger.decode(fields)

    assert {:error, "a webhook names its secret" <> _} =
             Trigger.decode(%{"webhook" => %{"secret" => "plain"}, "prompt" => "Go."})

    fields = Map.put(base, "every", 5)
    assert {:error, "every is a cron" <> _} = Trigger.decode(fields)

    fields = Map.put(base, "timezone", "Mars/Olympus")
    assert {:error, "\"Mars/Olympus\" is not a time zone"} = Trigger.decode(fields)

    assert {:error, "a trigger has a prompt" <> _} = Trigger.decode(%{"every" => "1h"})
    fields = Map.put(base, "name", "a/b")
    assert {:error, "a trigger's name holds" <> _} = Trigger.decode(fields)
    fields = Map.put(base, "name", 7)
    assert {:error, "a trigger's name is text"} = Trigger.decode(fields)

    fields = Map.put(base, "overlap", "maybe")
    assert {:error, "overlap is one of queue, settle, skip"} = Trigger.decode(fields)

    fields = Map.put(base, "feed", [1])
    assert {:error, "a feed is a URL" <> _} = Trigger.decode(fields)
    fields = Map.put(base, "feed", 1)
    assert {:error, "a feed is a URL" <> _} = Trigger.decode(fields)
    assert {:error, "a trigger is a map" <> _} = Trigger.decode("daily")
  end

  defmodule Price do
    @moduledoc "A source that reads a price's URL under `price`, for decoding alone."
    @behaviour Wardrik.Triggers.Source

    @impl true
    def key(_opts), do: "price"

    @impl true
    def decode(url, _opts) when is_binary(url), do: {:ok, url}
    def decode(_url, _opts), do: {:error, "price is a URL"}

    @impl true
    def encode(url, _opts), do: url

    @impl true
    def poll(%Wardrik.Triggers.Source.Poll{kept: kept}, _opts), do: {:nothing_new, kept}
  end

  test "reads the key of each source it's given, and polls one of them at most" do
    sources = [{Feed, []}, {Price, []}]
    fields = %{"every" => "1h", "price" => "https://shop.test/p.json", "prompt" => "Why?"}

    assert {:ok,
            %Trigger{polled: %Polled{source: {Price, []}, settings: "https://shop.test/p.json"}} =
              trigger} =
             Trigger.decode(fields, sources: sources)

    assert %{"price" => "https://shop.test/p.json"} = Trigger.encode(trigger)

    assert {:error, "price is not a setting of a trigger"} = Trigger.decode(fields)
    assert {:error, "price is a URL"} = Trigger.decode(%{fields | "price" => 1}, sources: sources)

    both = Map.put(fields, "feed", "https://a.test/rss")

    assert {:error, "a trigger polls only one of feed and price"} =
             Trigger.decode(both, sources: sources)

    hook = %{
      "webhook" => %{"secret" => "${HOOK}"},
      "price" => "https://shop.test/p.json",
      "prompt" => "Why?"
    }

    assert {:error, "a trigger with price needs every"} = Trigger.decode(hook, sources: sources)
  end
end
