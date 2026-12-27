defmodule Wardrik.TriggersTest do
  use ExUnit.Case, async: false

  alias Wardrik.Store.ETS
  alias Wardrik.Triggers.Runs
  alias Wardrik.Triggers.Test.FailingStore
  alias Wardrik.Triggers.Trigger

  @agent "acme/digest"

  setup context do
    store = ETS.new(name: :"store #{context.test}")
    name = :"triggers #{context.test}"
    answer = Map.get(context, :answer, :asked)

    start_supervised!({Wardrik.Store, store})

    start_supervised!(
      {Wardrik.Triggers,
       name: name,
       store: store,
       target: {Wardrik.Triggers.Test.Target, %{test: self(), answer: answer}},
       req_options: [plug: {Req.Test, __MODULE__}, retry_delay: 0],
       reconcile: :infinity}
    )

    %{
      triggers: name,
      store: Wardrik.Store.scope(store, "wardrik_triggers", format: Wardrik.Triggers.Records)
    }
  end

  defp due(store, triggers, name, ago) do
    :ok = come_due(store, name, ago)
    :ok = Wardrik.Triggers.reconcile(triggers)
  end

  defp come_due(store, name, ago) do
    key = "triggers/" <> URI.encode_www_form(@agent) <> "/" <> name
    {record, _vsn} = Wardrik.Store.lookup(store, key)

    next_at =
      DateTime.utc_now()
      |> DateTime.add(-ago)
      |> DateTime.to_iso8601()

    {:ok, _vsn} = Wardrik.Store.put(store, key, %{record | "next_at" => next_at})
    :ok
  end

  defp feed(items) do
    entries =
      Enum.map_join(items, fn id -> "<item><title>#{id}</title><guid>#{id}</guid></item>" end)

    "<rss><channel>#{entries}</channel></rss>"
  end

  defp serve(xml) do
    Req.Test.stub(__MODULE__, fn conn ->
      conn
      |> Plug.Conn.put_resp_header("etag", "\"v1\"")
      |> Plug.Conn.send_resp(200, xml)
    end)
  end

  test "says which triggers aren't started" do
    assert_raise ArgumentError, ~r/^MyApp.Missing isn't started/, fn ->
      Wardrik.Triggers.list(MyApp.Missing, "acme/digest")
    end
  end

  describe "keeping triggers" do
    test "gives an agent its triggers, each with its next run", %{triggers: triggers} do
      :ok =
        Wardrik.Triggers.put(triggers, @agent, [
          %{"name" => "daily", "every" => "0 9 * * *", "prompt" => "Go."}
        ])

      assert [{%Trigger{name: "daily"}, %DateTime{} = next_at}] =
               Wardrik.Triggers.list(triggers, @agent)

      assert DateTime.after?(next_at, DateTime.utc_now())
    end

    test "keeps a trigger's timer across reconciles until its next run changes", %{
      triggers: triggers,
      store: store
    } do
      :ok =
        Wardrik.Triggers.put(triggers, @agent, [
          %{"name" => "weekly", "every" => "168h", "prompt" => "Go."}
        ])

      scheduler = Module.concat(triggers, "Scheduler")
      key = {@agent, "weekly"}
      %{timers: %{^key => {_ref, timer, _next_at}}} = :sys.get_state(scheduler)

      for _each <- 1..3, do: :ok = Wardrik.Triggers.reconcile(triggers)

      assert %{timers: %{^key => {_ref, ^timer, _next_at}}} = :sys.get_state(scheduler)

      :ok = come_due(store, "weekly", -3600)
      :ok = Wardrik.Triggers.reconcile(triggers)

      assert %{timers: %{^key => {_ref, moved, _next_at}}} = :sys.get_state(scheduler)
      refute moved == timer
      assert Process.read_timer(timer) == false
    end

    test "gives each agent's earliest scheduled run, in one read", %{triggers: triggers} do
      :ok =
        Wardrik.Triggers.put(triggers, @agent, [
          %{"name" => "daily", "every" => "1d", "prompt" => "Go."},
          %{"name" => "hourly", "every" => "1h", "prompt" => "Go."}
        ])

      :ok =
        Wardrik.Triggers.put(triggers, "acme/other", [
          %{"name" => "hook", "webhook" => %{"secret" => "${HOOK_SECRET}"}, "prompt" => "Go."}
        ])

      [_daily, {_hourly, hourly}] = Wardrik.Triggers.list(triggers, @agent)

      assert Wardrik.Triggers.next_runs(triggers, [@agent, "acme/other", "acme/none"]) ==
               %{@agent => hourly}
    end

    test "keeps a trigger's next run while its clock stays, and replaces the rest", %{
      triggers: triggers
    } do
      :ok =
        Wardrik.Triggers.put(triggers, @agent, [
          %{"name" => "a", "every" => "1d", "prompt" => "Go."},
          %{"name" => "b", "every" => "1h", "prompt" => "Go."}
        ])

      [{_a, next_at}, _b] = Wardrik.Triggers.list(triggers, @agent)

      :ok =
        Wardrik.Triggers.put(triggers, @agent, [
          %{"name" => "a", "every" => "1d", "prompt" => "Changed."}
        ])

      assert [{%Trigger{prompt: "Changed."}, ^next_at}] = Wardrik.Triggers.list(triggers, @agent)

      :ok =
        Wardrik.Triggers.put(triggers, @agent, [
          %{"name" => "a", "every" => "2d", "prompt" => "Go."}
        ])

      assert [{_a, moved}] = Wardrik.Triggers.list(triggers, @agent)
      refute moved == next_at

      :ok = Wardrik.Triggers.put(triggers, @agent, [])
      assert Wardrik.Triggers.list(triggers, @agent) == []
    end

    test "reads triggers without a timezone in the agent's, and moves them when it changes", %{
      triggers: triggers
    } do
      fields = [%{"name" => "a", "every" => "0 9 * * *", "prompt" => "Go."}]
      :ok = Wardrik.Triggers.put(triggers, @agent, fields, timezone: "America/Los_Angeles")

      assert [{%Trigger{timezone: "America/Los_Angeles"}, la}] =
               Wardrik.Triggers.list(triggers, @agent)

      assert %DateTime{hour: 9} =
               DateTime.shift_zone!(la, "America/Los_Angeles", Tz.TimeZoneDatabase)

      :ok = Wardrik.Triggers.put(triggers, @agent, fields, timezone: "Europe/Berlin")

      assert [{%Trigger{timezone: "Europe/Berlin"}, berlin}] =
               Wardrik.Triggers.list(triggers, @agent)

      assert %DateTime{hour: 9} =
               DateTime.shift_zone!(berlin, "Europe/Berlin", Tz.TimeZoneDatabase)
    end

    test "runs a single time with an offset at that time, in an agent with a zone", %{
      triggers: triggers,
      store: store
    } do
      fields = [%{"name" => "once", "at" => "2099-11-17T17:00:00Z", "prompt" => "Go."}]
      :ok = Wardrik.Triggers.put(triggers, @agent, fields, timezone: "America/Los_Angeles")

      assert [{%Trigger{name: "once"}, ~U[2099-11-17 17:00:00Z]}] =
               Wardrik.Triggers.list(triggers, @agent)

      key = "triggers/" <> URI.encode_www_form(@agent) <> "/once"
      {%{"trigger" => saved}, _vsn} = Wardrik.Store.lookup(store, key)
      refute Map.has_key?(saved, "timezone")
    end

    @tag :capture_log
    test "clears the next run of a trigger that no longer reads", %{
      triggers: triggers,
      store: store
    } do
      fields = [%{"name" => "daily", "every" => "1d", "prompt" => "Go."}]
      :ok = Wardrik.Triggers.put(triggers, @agent, fields)

      key = "triggers/" <> URI.encode_www_form(@agent) <> "/daily"
      {record, _vsn} = Wardrik.Store.lookup(store, key)
      broken = put_in(record, ["trigger", "timezone"], "Nowhere/Zone")
      {:ok, _vsn} = Wardrik.Store.put(store, key, broken)

      scheduler =
        triggers
        |> Module.concat("Scheduler")
        |> Process.whereis()

      :erlang.trace(scheduler, true, [:receive])
      due(store, triggers, "daily", 60)
      assert_receive {:trace, ^scheduler, :receive, {:due, {@agent, "daily"}, _ref}}
      _state = :sys.get_state(scheduler)

      assert Wardrik.Triggers.next_at(triggers) == nil
    end

    test "sets and removes one trigger, and says what doesn't read", %{triggers: triggers} do
      assert {:ok, %Trigger{name: "hook"}} =
               Wardrik.Triggers.set(triggers, @agent, %{
                 "name" => "hook",
                 "webhook" => %{"secret" => "${HOOK_SECRET}"},
                 "prompt" => "Go."
               })

      assert [{%Trigger{name: "hook"}, nil}] = Wardrik.Triggers.list(triggers, @agent)
      assert :ok = Wardrik.Triggers.remove(triggers, agent_id: @agent, name: "hook")

      assert {:error, :not_found} =
               Wardrik.Triggers.remove(triggers, agent_id: @agent, name: "hook")

      assert {:error, "a trigger has every, at, or a webhook"} =
               Wardrik.Triggers.set(triggers, @agent, %{"prompt" => "Go."})

      assert {:error, "a trigger has every" <> _} =
               Wardrik.Triggers.put(triggers, @agent, [%{"prompt" => "Go."}])
    end

    test "says when the store fails partway, and finishes the change when put again", context do
      store_name = :"failing #{context.test}"
      store = FailingStore.new(store_name)
      triggers = :"failing triggers #{context.test}"
      start_supervised!({Wardrik.Store, store}, id: :failing_store)

      start_supervised!(
        {Wardrik.Triggers,
         name: triggers,
         store: store,
         target: {Wardrik.Triggers.Test.Target, %{test: self(), answer: :asked}},
         reconcile: :infinity},
        id: :failing_triggers
      )

      before = for name <- ~w(a b c), do: %{"name" => name, "every" => "1d", "prompt" => "Go."}
      later = for name <- ~w(a d), do: %{"name" => name, "every" => "1d", "prompt" => "Again."}

      for n <- 1..4 do
        :ok = Wardrik.Triggers.put(triggers, @agent, before)
        FailingStore.fail_on(store, n)

        assert {:error, :unavailable} = Wardrik.Triggers.put(triggers, @agent, later)
        assert :ok = Wardrik.Triggers.put(triggers, @agent, later)

        assert [{%Trigger{name: "a", prompt: "Again."}, _}, {%Trigger{name: "d"}, _}] =
                 Wardrik.Triggers.list(triggers, @agent)
      end

      FailingStore.fail_on(store, 1)
      assert {:error, :unavailable} = Wardrik.Triggers.set(triggers, @agent, hd(before))
      assert [{%Trigger{prompt: "Again."}, _}, _d] = Wardrik.Triggers.list(triggers, @agent)
    end
  end

  describe "on a clock" do
    setup %{triggers: triggers} do
      :ok =
        Wardrik.Triggers.put(triggers, @agent, [
          %{"name" => "daily", "every" => "1d", "prompt" => "Write it."}
        ])
    end

    test "asks the agent once its trigger comes due, and moves its next run on", %{
      triggers: triggers,
      store: store
    } do
      due(store, triggers, "daily", 5)

      assert_receive {:asked, @agent, "Write it.", [trigger: "daily", overlap: :skip, labels: []]}

      assert_receive {:fired, @agent, "daily", :asked}

      assert [{_daily, next_at}] = Wardrik.Triggers.list(triggers, @agent)
      assert DateTime.diff(next_at, DateTime.utc_now(), :hour) >= 23
    end

    @tag answer: :busy
    test "says when the agent was busy", %{triggers: triggers, store: store} do
      due(store, triggers, "daily", 5)
      assert_receive {:fired, @agent, "daily", :busy}
    end

    @tag answer: {:error, :down}
    test "says when asking failed", %{triggers: triggers, store: store} do
      due(store, triggers, "daily", 5)
      assert_receive {:fired, @agent, "daily", :failed}
    end

    test "arms its triggers again when the clock jumps, as after the machine slept", %{
      triggers: triggers,
      store: store
    } do
      :ok = come_due(store, "daily", 5)
      refute_receive {:asked, @agent, _prompt, _opts}, 100

      scheduler = Module.concat(triggers, "Scheduler")
      send(scheduler, {:CHANGE, make_ref(), :time_offset, :clock_service, 0})

      assert_receive {:asked, @agent, "Write it.", _opts}
      assert_receive {:fired, @agent, "daily", :asked}
    end

    test "runs once for what it missed, or lets it go", %{triggers: triggers, store: store} do
      due(store, triggers, "daily", 600)
      assert_receive {:asked, @agent, "Write it.", _opts}
      assert_receive {:fired, @agent, "daily", :asked}

      :ok =
        Wardrik.Triggers.put(triggers, @agent, [
          %{"name" => "daily", "every" => "1d", "missed" => "skip", "prompt" => "Write it."}
        ])

      due(store, triggers, "daily", 600)

      assert_receive {:fired, @agent, "daily", :missed}
      refute_received {:asked, _agent, _prompt, _opts}
    end
  end

  describe "once, at a time" do
    defp ahead(seconds) do
      DateTime.utc_now()
      |> DateTime.add(seconds)
      |> DateTime.truncate(:second)
    end

    test "asks the agent once, queued, and never again", %{triggers: triggers, store: store} do
      at = ahead(3600)

      assert {:ok, %Trigger{overlap: :queue}} =
               Wardrik.Triggers.set(triggers, @agent, %{
                 "name" => "launch",
                 "at" => DateTime.to_iso8601(at),
                 "prompt" => "Post it."
               })

      assert [{_launch, ^at}] = Wardrik.Triggers.list(triggers, @agent)

      due(store, triggers, "launch", 5)

      assert_receive {:asked, @agent, "Post it.",
                      [trigger: "launch", overlap: :queue, labels: []]}

      assert_receive {:fired, @agent, "launch", :asked}
      assert_receive {:last, @agent, "launch"}

      assert [{_launch, nil}] = Wardrik.Triggers.list(triggers, @agent)
      :ok = Wardrik.Triggers.reconcile(triggers)
      refute_receive {:asked, _agent, _prompt, _opts}, 100
    end

    test "asks in the conversation it names", %{triggers: triggers, store: store} do
      assert {:ok, %Trigger{ask_in: "C1"}} =
               Wardrik.Triggers.set(triggers, @agent, %{
                 "name" => "follow-up",
                 "at" => DateTime.to_iso8601(ahead(3600)),
                 "prompt" => "Check the launch.",
                 "ask_in" => "C1"
               })

      due(store, triggers, "follow-up", 5)

      assert_receive {:asked, @agent, "Check the launch.",
                      [trigger: "follow-up", overlap: :queue, labels: [], conversation: "C1"]}
    end

    test "asks each run in a new conversation when it clears history", %{
      triggers: triggers,
      store: store
    } do
      soon =
        3600
        |> ahead()
        |> DateTime.to_iso8601()

      fields = %{
        "name" => "sweep",
        "at" => soon,
        "prompt" => "Check the queue.",
        "history" => "clear"
      }

      assert {:ok, %Trigger{history: :clear}} = Wardrik.Triggers.set(triggers, @agent, fields)

      due(store, triggers, "sweep", 5)

      assert_receive {:asked, @agent, "Check the queue.", opts}
      assert "sweep-" <> _suffix = first = Keyword.fetch!(opts, :conversation)
      assert_receive {:last, @agent, "sweep"}

      later =
        7200
        |> ahead()
        |> DateTime.to_iso8601()

      {:ok, _trigger} = Wardrik.Triggers.set(triggers, @agent, %{fields | "at" => later})

      due(store, triggers, "sweep", 5)

      assert_receive {:asked, @agent, "Check the queue.", opts}
      assert "sweep-" <> _suffix = second = Keyword.fetch!(opts, :conversation)
      assert first != second
    end

    test "moves its run when its time changes", %{triggers: triggers} do
      launch_at =
        3600
        |> ahead()
        |> DateTime.to_iso8601()

      fields = %{"name" => "launch", "at" => launch_at, "prompt" => "Go."}
      {:ok, _trigger} = Wardrik.Triggers.set(triggers, @agent, fields)

      later = ahead(7200)

      {:ok, _trigger} =
        Wardrik.Triggers.set(triggers, @agent, %{fields | "at" => DateTime.to_iso8601(later)})

      assert [{_launch, ^later}] = Wardrik.Triggers.list(triggers, @agent)
    end

    test "refuses a time that's past, but keeps one a definition still holds", %{
      triggers: triggers
    } do
      past = %{
        "name" => "launch",
        "at" => "2026-01-05T09:00",
        "timezone" => "Europe/Berlin",
        "prompt" => "Go."
      }

      assert {:error, "at 2026-01-05T09:00 Europe/Berlin has passed"} =
               Wardrik.Triggers.set(triggers, @agent, past)

      assert {:error, "at 2026-01-05T08:00:00Z has passed"} =
               Wardrik.Triggers.set(triggers, @agent, %{
                 "at" => "2026-01-05T08:00:00Z",
                 "prompt" => "Go."
               })

      assert :ok = Wardrik.Triggers.put(triggers, @agent, [past])
      assert [{%Trigger{name: "launch"}, nil}] = Wardrik.Triggers.list(triggers, @agent)
    end

    test "lets a late run go when it says so", %{triggers: triggers, store: store} do
      {:ok, _trigger} =
        Wardrik.Triggers.set(triggers, @agent, %{
          "name" => "launch",
          "at" => DateTime.to_iso8601(ahead(3600)),
          "missed" => "skip",
          "prompt" => "Go."
        })

      due(store, triggers, "launch", 600)

      assert_receive {:fired, @agent, "launch", :missed}
      assert_receive {:last, @agent, "launch"}
      refute_received {:asked, _agent, _prompt, _opts}
    end
  end

  describe "watching a feed" do
    setup %{triggers: triggers} do
      :ok =
        Wardrik.Triggers.put(triggers, @agent, [
          %{
            "name" => "rivals",
            "every" => "6h",
            "feed" => "https://r.test/rss",
            "prompt" => "What changed?"
          }
        ])
    end

    test "notes what a feed holds first, then asks about what's new", %{
      triggers: triggers,
      store: store
    } do
      serve(feed(["r-1"]))
      due(store, triggers, "rivals", 5)
      assert_receive {:fired, @agent, "rivals", :nothing_new}

      serve(feed(["r-2", "r-1"]))
      due(store, triggers, "rivals", 5)
      assert_receive {:asked, @agent, "What changed?\n\nr-2", opts}
      assert opts[:labels] == ["outside"]
      assert_receive {:fired, @agent, "rivals", :asked}

      Req.Test.stub(__MODULE__, fn conn ->
        assert Plug.Conn.get_req_header(conn, "if-none-match") == ["\"v1\""]
        Plug.Conn.send_resp(conn, 304, "")
      end)

      due(store, triggers, "rivals", 5)
      assert_receive {:fired, @agent, "rivals", :nothing_new}
    end

    test "fails a run when no feed reads", %{triggers: triggers, store: store} do
      Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, 500, "down"))
      due(store, triggers, "rivals", 5)
      assert_receive {:fired, @agent, "rivals", :failed}

      serve("not xml at all <")
      due(store, triggers, "rivals", 5)
      assert_receive {:fired, @agent, "rivals", :failed}
    end
  end

  defmodule Level do
    @moduledoc "A source that reads a number from an `Agent` the test sets, under `level`."
    @behaviour Wardrik.Triggers.Source

    @impl true
    def key(_opts), do: "level"

    @impl true
    def decode(name, _opts) when is_binary(name), do: {:ok, name}
    def decode(_name, _opts), do: {:error, "level names a gauge"}

    @impl true
    def encode(name, _opts), do: name

    @impl true
    def poll(%Wardrik.Triggers.Source.Poll{agent: agent, kept: kept}, opts) do
      gauge = Keyword.fetch!(opts, :gauge)
      test = Keyword.fetch!(opts, :test)
      send(test, {:polled_for, agent})

      case Agent.get(gauge, & &1) do
        :down -> {:error, "the gauge is down"}
        level when level == kept -> {:nothing_new, kept}
        level when is_nil(kept) -> {:nothing_new, level}
        level -> {:new, "The level went from #{kept} to #{level}.", level}
      end
    end
  end

  describe "polling a source" do
    setup context do
      store = ETS.new(name: :"source store #{context.test}")
      name = :"source #{context.test}"
      gauge = start_supervised!({Agent, fn -> 1 end})
      start_supervised!({Wardrik.Store, store}, id: :source_store)

      start_supervised!(
        {Wardrik.Triggers,
         name: name,
         store: store,
         target: {Wardrik.Triggers.Test.Target, %{test: self(), answer: :asked}},
         sources: [{Level, gauge: gauge, test: self()}],
         reconcile: :infinity},
        id: :source_triggers
      )

      :ok =
        Wardrik.Triggers.put(name, @agent, [
          %{"name" => "tank", "every" => "1h", "level" => "tank", "prompt" => "Refill?"}
        ])

      %{
        polling: name,
        gauge: gauge,
        polling_store:
          Wardrik.Store.scope(store, "wardrik_triggers", format: Wardrik.Triggers.Records)
      }
    end

    test "asks only when the source finds something new, with what it found as outside content",
         %{polling: triggers, polling_store: store, gauge: gauge} do
      assert [%Runs{name: "tank", last_at: nil}] = Wardrik.Triggers.runs(triggers, @agent)

      due(store, triggers, "tank", 5)
      assert_receive {:polled_for, @agent}
      assert_receive {:fired, @agent, "tank", :nothing_new}

      due(store, triggers, "tank", 5)
      assert_receive {:fired, @agent, "tank", :nothing_new}

      Agent.update(gauge, fn _level -> 3 end)
      due(store, triggers, "tank", 5)
      assert_receive {:asked, @agent, "Refill?\n\nThe level went from 1 to 3.", opts}
      assert opts[:labels] == ["outside"]
      assert_receive {:fired, @agent, "tank", :asked}

      Agent.update(gauge, fn _level -> :down end)
      due(store, triggers, "tank", 5)
      assert_receive {:fired, @agent, "tank", :failed}

      assert [
               %Runs{name: "tank", last_status: :failed, last_at: %DateTime{}} =
                 runs
             ] = Wardrik.Triggers.runs(triggers, @agent)

      assert DateTime.after?(runs.next_at, DateTime.utc_now())

      # A failed poll keeps what the last poll found.
      Agent.update(gauge, fn _level -> 3 end)
      due(store, triggers, "tank", 5)
      assert_receive {:fired, @agent, "tank", :nothing_new}
    end

    @tag :capture_log
    test "keeps a trigger whose source it's no longer given, and doesn't run it",
         %{polling_store: store} = context do
      raw = ETS.new(name: :"source store #{context.test}")
      :ok = stop_supervised(:source_triggers)
      name = :"without source #{context.test}"

      start_supervised!(
        {Wardrik.Triggers,
         name: name,
         store: raw,
         target: {Wardrik.Triggers.Test.Target, %{test: self(), answer: :asked}},
         reconcile: :infinity},
        id: :without_source
      )

      assert Wardrik.Triggers.list(name, @agent) == []
      assert [%Runs{name: "tank"}] = Wardrik.Triggers.runs(name, @agent)

      due(store, name, "tank", 5)
      refute_receive {:fired, @agent, "tank", _status}

      assert name
             |> Module.concat("Scheduler")
             |> GenServer.whereis()
             |> Process.alive?()

      assert [_kept] = Wardrik.Triggers.runs(name, @agent)
    end

    test "refuses a trigger whose source key it wasn't given", %{triggers: triggers} do
      assert {:error, "level is not a setting of a trigger"} =
               Wardrik.Triggers.set(triggers, @agent, %{
                 "every" => "1h",
                 "level" => "tank",
                 "prompt" => "Refill?"
               })
    end
  end

  describe "pausing" do
    setup %{triggers: triggers} do
      :ok =
        Wardrik.Triggers.put(triggers, @agent, [
          %{"name" => "daily", "every" => "1d", "prompt" => "Write it."}
        ])
    end

    defp record(store, name) do
      key = "triggers/" <> URI.encode_www_form(@agent) <> "/" <> name
      {record, _vsn} = Wardrik.Store.lookup(store, key)
      record
    end

    test "keeps a paused trigger from running, and runs it from now once resumed", %{
      triggers: triggers
    } do
      daily = [agent_id: @agent, name: "daily"]

      assert :ok = Wardrik.Triggers.pause(triggers, daily)
      assert :unchanged = Wardrik.Triggers.pause(triggers, daily)
      assert [{_daily, nil}] = Wardrik.Triggers.list(triggers, @agent)

      assert [%Runs{next_at: nil, paused_at: %DateTime{}, paused_reason: :requested}] =
               Wardrik.Triggers.runs(triggers, @agent)

      :ok =
        Wardrik.Triggers.put(triggers, @agent, [
          %{"name" => "daily", "every" => "2d", "prompt" => "Changed."}
        ])

      assert [{%Trigger{prompt: "Changed."}, nil}] = Wardrik.Triggers.list(triggers, @agent)

      assert :ok = Wardrik.Triggers.resume(triggers, daily)
      assert :unchanged = Wardrik.Triggers.resume(triggers, daily)

      assert [%Runs{next_at: %DateTime{} = next_at, paused_at: nil, paused_reason: nil}] =
               Wardrik.Triggers.runs(triggers, @agent)

      assert DateTime.diff(next_at, DateTime.utc_now(), :hour) >= 47
    end

    test "says there's no such trigger", %{triggers: triggers} do
      missing = [agent_id: @agent, name: "missing"]
      assert {:error, :not_found} = Wardrik.Triggers.pause(triggers, missing)
      assert {:error, :not_found} = Wardrik.Triggers.resume(triggers, missing)
    end

    @tag answer: {:error, :down}
    test "pauses itself once its failed runs in a row reach max_failures", %{
      triggers: triggers,
      store: store
    } do
      :ok =
        Wardrik.Triggers.put(triggers, @agent, [
          %{"name" => "daily", "every" => "1d", "prompt" => "Write it.", "max_failures" => 2}
        ])

      due(store, triggers, "daily", 5)
      assert_receive {:fired, @agent, "daily", :failed}
      assert %{"failures" => 1} = record(store, "daily")
      refute_received {:paused, _agent, _trigger}

      due(store, triggers, "daily", 5)
      assert_receive {:fired, @agent, "daily", :failed}
      assert_receive {:paused, @agent, "daily"}

      assert [%Runs{next_at: nil, paused_reason: :failures}] =
               Wardrik.Triggers.runs(triggers, @agent)

      assert :ok = Wardrik.Triggers.resume(triggers, agent_id: @agent, name: "daily")
      assert %{"failures" => 0, "next_at" => next_at} = record(store, "daily")
      assert next_at
    end

    test "counts only failed runs in a row", %{triggers: triggers, store: store} do
      due(store, triggers, "daily", 5)
      assert_receive {:fired, @agent, "daily", :asked}
      assert %{"failures" => 0} = record(store, "daily")
      daily = record(store, "daily")
      refute Map.has_key?(daily, "paused")
    end
  end

  describe "a record an earlier release kept" do
    test "counts no failures in a record from before pausing", %{
      triggers: triggers,
      store: store
    } do
      :ok =
        Wardrik.Triggers.put(triggers, @agent, [
          %{"name" => "daily", "every" => "1d", "prompt" => "Go."}
        ])

      key = "triggers/" <> URI.encode_www_form(@agent) <> "/daily"
      {record, _vsn} = Wardrik.Store.lookup(store, key)
      plain = %{store | format: Wardrik.Store.Format.JSON}
      {:ok, _vsn} = Wardrik.Store.put(plain, key, Map.delete(record, "failures"))

      assert {%{"failures" => 0}, _vsn} = Wardrik.Store.lookup(store, key)
    end

    test "reads a feed's state, so the feed asks only about entries it hadn't seen",
         %{triggers: triggers, store: store} do
      :ok =
        Wardrik.Triggers.put(triggers, @agent, [
          %{
            "name" => "rivals",
            "every" => "6h",
            "feed" => "https://r.test/rss",
            "prompt" => "New?"
          }
        ])

      key = "triggers/" <> URI.encode_www_form(@agent) <> "/rivals"
      plain = %{store | format: Wardrik.Store.Format.JSON}
      {record, _vsn} = Wardrik.Store.lookup(store, key)

      seen = %{"https://r.test/rss" => %{"seen" => ["r-1"], "etag" => nil, "modified" => nil}}
      {:ok, _vsn} = Wardrik.Store.put(plain, key, Map.put(record, "feeds", seen))

      assert {%{"polled" => ^seen} = upcast, _vsn} = Wardrik.Store.lookup(store, key)
      refute Map.has_key?(upcast, "feeds")

      serve(feed(["r-2", "r-1"]))
      due(store, triggers, "rivals", 5)
      assert_receive {:asked, @agent, "New?\n\nr-2", _opts}
    end
  end

  defmodule Handoff do
    @moduledoc "Takes a request's ask from the outside, and passes on every other."
    @behaviour Wardrik.Triggers.Handoff

    @impl true
    def handoff(%{labels: ["outside"]} = ask, test) do
      send(test, {:handed, ask.agent, ask.trigger, ask.instructions, ask.outside})
      :asked
    end

    def handoff(_ask, _test), do: :pass
  end

  describe "with a handoff" do
    setup %{store: _store} = context do
      store = ETS.new(name: :"handoff store #{context.test}")
      name = :"handoff #{context.test}"
      start_supervised!({Wardrik.Store, store}, id: :handoff_store)

      start_supervised!(
        {Wardrik.Triggers,
         name: name,
         store: store,
         target: {Wardrik.Triggers.Test.Target, %{test: self(), answer: :asked}},
         handoff: {Handoff, self()},
         reconcile: :infinity},
        id: :handoff_triggers
      )

      :ok =
        Wardrik.Triggers.put(name, @agent, [
          %{
            "name" => "issues",
            "webhook" => %{"secret" => "${HOOK_SECRET}"},
            "prompt" => "Triage it."
          },
          %{"name" => "soon", "at" => "2099-01-01T09:00:00Z", "prompt" => "Go."}
        ])

      %{
        handed: name,
        handed_store:
          Wardrik.Store.scope(store, "wardrik_triggers", format: Wardrik.Triggers.Records)
      }
    end

    test "hands a request's ask to the host, and remembers it was asked", %{handed: triggers} do
      request = %{
        body: "{\"id\":1}",
        headers: %{"authorization" => "Bearer s3cret"},
        path_secret: nil
      }

      assert :ok =
               Wardrik.Triggers.deliver(triggers,
                 agent_id: @agent,
                 name: "issues",
                 request: request
               )

      assert_receive {:handed, @agent, "issues", "Triage it.", "{\"id\":1}"}
      assert_receive {:fired, @agent, "issues", :asked}
      refute_received {:asked, _agent, _prompt, _opts}

      assert :ok =
               Wardrik.Triggers.deliver(triggers,
                 agent_id: @agent,
                 name: "issues",
                 request: request
               )

      refute_receive {:handed, _agent, _trigger, _instructions, _outside}
    end

    test "lets a clock's ask through to the agent", %{handed: triggers, handed_store: store} do
      key = "triggers/" <> URI.encode_www_form(@agent) <> "/soon"
      {record, _vsn} = Wardrik.Store.lookup(store, key)

      past =
        DateTime.utc_now()
        |> DateTime.add(-60)
        |> DateTime.to_iso8601()

      {:ok, _vsn} = Wardrik.Store.put(store, key, %{record | "next_at" => past})
      :ok = Wardrik.Triggers.reconcile(triggers)

      assert_receive {:asked, @agent, "Go.", _opts}
      refute_received {:handed, _agent, _trigger, _instructions, _outside}
    end
  end

  describe "receiving a webhook" do
    setup %{triggers: triggers} do
      :ok =
        Wardrik.Triggers.put(triggers, @agent, [
          %{
            "name" => "issues",
            "webhook" => %{"secret" => "${HOOK_SECRET}"},
            "prompt" => "Triage it."
          },
          %{"name" => "signed", "webhook" => %{"secret" => "${MISSING}"}, "prompt" => "Go."},
          %{"name" => "daily", "every" => "1d", "prompt" => "Go."},
          %{
            "name" => "errors",
            "webhook" => %{
              "secret" => "${HOOK_SECRET}",
              "verify" => "hmac",
              "header" => "Sentry-Hook-Signature",
              "when" => "event.action == 'created'"
            },
            "prompt" => "Fix it."
          },
          %{
            "name" => "ci",
            "webhook" => %{
              "secret" => "${HOOK_SECRET}",
              "when" =>
                "(event.action == 'completed' && event.run.conclusion == 'failure') || event.action == 'requested'"
            },
            "prompt" => "A run failed."
          }
        ])
    end

    defp hook(body, secret \\ "s3cret"),
      do: %{body: body, headers: %{"authorization" => "Bearer " <> secret}, path_secret: nil}

    test "asks once about a request signed with an HMAC, however often it's sent", %{
      triggers: triggers
    } do
      body = ~s({"action":"created","data":{"issue":{"id":"42"}}})
      mac = :crypto.mac(:hmac, :sha256, "s3cret", body)
      signature = Base.encode16(mac, case: :lower)
      request = %{body: body, headers: %{"sentry-hook-signature" => signature}, path_secret: nil}

      deliver = fn ->
        Wardrik.Triggers.deliver(triggers, agent_id: @agent, name: "errors", request: request)
      end

      assert :ok = deliver.()
      assert_receive {:asked, @agent, "Fix it.\n\n" <> ^body, _opts}

      assert :ok = deliver.()
      refute_receive {:asked, _agent, _prompt, _opts}

      forged = %{request | headers: %{"sentry-hook-signature" => String.duplicate("0", 64)}}

      assert {:error, :not_found} =
               Wardrik.Triggers.deliver(triggers,
                 agent_id: @agent,
                 name: "errors",
                 request: forged
               )
    end

    test "asks the agent about each request once", %{triggers: triggers} do
      assert :ok =
               Wardrik.Triggers.deliver(triggers,
                 agent_id: @agent,
                 name: "issues",
                 request: hook("{\"id\":1}")
               )

      assert_receive {:asked, @agent, "Triage it.\n\n{\"id\":1}",
                      [trigger: "issues", overlap: :queue, labels: ["outside"]]}

      assert_receive {:fired, @agent, "issues", :asked}

      assert :ok =
               Wardrik.Triggers.deliver(triggers,
                 agent_id: @agent,
                 name: "issues",
                 request: hook("{\"id\":1}")
               )

      refute_received {:asked, _agent, _prompt, _opts}
    end

    test "turns away what doesn't prove itself, or isn't a webhook", %{triggers: triggers} do
      assert {:error, :not_found} =
               Wardrik.Triggers.deliver(triggers,
                 agent_id: @agent,
                 name: "issues",
                 request: hook("{}", "nope")
               )

      assert {:error, :not_found} =
               Wardrik.Triggers.deliver(triggers,
                 agent_id: @agent,
                 name: "signed",
                 request: hook("{}")
               )

      assert {:error, :not_found} =
               Wardrik.Triggers.deliver(triggers,
                 agent_id: @agent,
                 name: "daily",
                 request: hook("{}")
               )

      assert {:error, :not_found} =
               Wardrik.Triggers.deliver(triggers,
                 agent_id: @agent,
                 name: "missing",
                 request: hook("{}")
               )

      refute_received {:asked, _agent, _prompt, _opts}
    end

    test "asks only about a request for which its when is true", %{triggers: triggers} do
      deliver = fn body ->
        Wardrik.Triggers.deliver(triggers, agent_id: @agent, name: "ci", request: hook(body))
      end

      assert :ok = deliver.(~s({"action":"completed","run":{"conclusion":"success"}}))
      assert_receive {:fired, @agent, "ci", :unmatched}
      assert :ok = deliver.("not json")
      assert_receive {:fired, @agent, "ci", :unmatched}
      refute_received {:asked, _agent, _prompt, _opts}

      assert :ok = deliver.(~s({"action":"completed","run":{"conclusion":"FAILURE"}}))
      assert_receive {:asked, @agent, "A run failed.\n\n" <> _body, _opts}
      assert :ok = deliver.(~s({"action":"requested"}))
      assert_receive {:asked, @agent, _prompt, _opts}
    end

    test "turns requests away while paused, once they prove themselves", %{triggers: triggers} do
      :ok = Wardrik.Triggers.pause(triggers, agent_id: @agent, name: "issues")

      assert {:error, :paused} =
               Wardrik.Triggers.deliver(triggers,
                 agent_id: @agent,
                 name: "issues",
                 request: hook("{}")
               )

      assert {:error, :not_found} =
               Wardrik.Triggers.deliver(triggers,
                 agent_id: @agent,
                 name: "issues",
                 request: hook("{}", "nope")
               )

      refute_received {:asked, _agent, _prompt, _opts}
      refute_received {:fired, _agent, _trigger, _status}
    end

    @tag answer: :busy
    test "says when it can't be asked now, and asks again when it's sent again", %{
      triggers: triggers
    } do
      assert {:error, :busy} =
               Wardrik.Triggers.deliver(triggers,
                 agent_id: @agent,
                 name: "issues",
                 request: hook("{}")
               )

      assert {:error, :busy} =
               Wardrik.Triggers.deliver(triggers,
                 agent_id: @agent,
                 name: "issues",
                 request: hook("{}")
               )

      assert_receive {:asked, @agent, _prompt, _opts}
      assert_receive {:asked, @agent, _prompt, _opts}
    end
  end
end
