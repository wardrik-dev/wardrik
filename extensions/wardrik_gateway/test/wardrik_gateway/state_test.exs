defmodule WardrikGateway.StateTest do
  use ExUnit.Case, async: true

  alias WardrikGateway.Settings
  alias WardrikGateway.State

  @haiku "anthropic:claude-haiku-4-5-20251001"
  @mini "openai:gpt-4o-mini"
  @turbo "zai_coding_plan:glm-5-turbo"
  @glm "zai_coding_plan:glm-5.3"
  @flash "zai_coding_plan:glm-5.3-flash"

  defp state(opts) do
    opts
    |> Settings.new!()
    |> State.new()
  end

  defp fail(state, model, times),
    do:
      Enum.reduce(1..times, state, fn _time, state ->
        elem(State.report(state, model, :failed, 0), 1)
      end)

  # Asks for a call to `models` at `now`, willing to wait until `deadline`. Returns its answer, or
  # `:waiting` while it's queued, and the ref it's released by.
  defp ask(state, models, now, deadline) do
    request = %{
      ref: make_ref(),
      caller: {self(), make_ref()},
      models: models,
      deadline: deadline
    }

    {answers, state} = State.request(state, request, now)
    {answer(answers, request.ref), request.ref, state}
  end

  defp answer(answers, ref),
    do: Enum.find_value(answers, :waiting, fn {request, reply} -> request.ref == ref && reply end)

  defp admit(state, models, now, deadline \\ nil) do
    {answer, _ref, state} = ask(state, models, now, deadline || now)
    {answer, state}
  end

  defp free(state, ref, now) do
    state
    |> State.release(ref)
    |> State.serve(now)
  end

  test "sends calls over a provider's most to a fallback, or queues them" do
    state = state(max_per_provider: 2)
    {{:go, @turbo, _admission}, held, state} = ask(state, [@turbo], 0, 1_000)
    {{:go, @glm, _admission}, _held, state} = ask(state, [@glm], 0, 1_000)

    assert {{:go, @mini, %{full: [@flash]}}, _ref, state} = ask(state, [@flash, @mini], 0, 1_000)
    assert {:waiting, queued, state} = ask(state, [@flash], 0, 1_000)

    {answers, _state} = free(state, held, 10)
    assert {:go, @flash, %{queued: 10}} = answer(answers, queued)
  end

  test "plans a model's fallbacks after it" do
    state = state(fallbacks: %{@haiku => [@mini]})
    assert {[@haiku, @mini], 600_000} = State.plan(state, @haiku)

    state = state([])
    assert {[@mini], 600_000} = State.plan(state, @mini)
  end

  for max_concurrency <- [%{}, %{@haiku => 10, @mini => 10}] do
    @max_concurrency max_concurrency

    test "opens a model's breaker after its failures, and skips to the next model, with #{inspect(max_concurrency)} concurrency" do
      state =
        fail(
          state(breaker: [failures: 2, open_for: 1_000], max_concurrency: @max_concurrency),
          @haiku,
          1
        )

      assert {{:go, @haiku, %{hold: 0}}, _state} = admit(state, [@haiku, @mini], 0)

      assert {[{[:wardrik_gateway, :breaker_opened], %{model: @haiku}}], state} =
               State.report(state, @haiku, :failed, 0)

      assert {{:go, @mini, %{hold: 0, full: []}}, _state} = admit(state, [@haiku, @mini], 0)
      assert {:unavailable, _state} = admit(state, [@haiku], 0, 999)
      assert {:waiting, state} = admit(state, [@haiku], 0, 1_000)
      assert State.wake(state, 0) == 1_000
      assert {[{_request, {:go, @haiku, %{queued: 1_000}}}], _state} = State.serve(state, 1_000)
    end

    test "lets one call try an open model again, and closes or reopens on its answer, with #{inspect(max_concurrency)} concurrency" do
      state =
        fail(
          state(breaker: [failures: 1, open_for: 1_000], max_concurrency: @max_concurrency),
          @haiku,
          1
        )

      assert {{:go, @haiku, _admission}, probing} = admit(state, [@haiku], 1_000)
      assert {:unavailable, _state} = admit(probing, [@haiku], 1_000)

      assert {[{[:wardrik_gateway, :breaker_closed], %{model: @haiku}}], closed} =
               State.report(probing, @haiku, {:ok, 0}, 1_000)

      assert {{:go, @haiku, _admission}, _state} = admit(closed, [@haiku], 1_000)

      assert {[{[:wardrik_gateway, :breaker_opened], _model}], reopened} =
               State.report(probing, @haiku, :failed, 1_000)

      assert {:unavailable, _state} = admit(reopened, [@haiku], 1_000, 1_999)
    end

    test "lets a minute's requests through, then spaces the rest, with #{inspect(max_concurrency)} concurrency" do
      state =
        state(
          limits: %{"anthropic" => [requests_per_minute: 2]},
          max_concurrency: @max_concurrency
        )

      {{:go, @haiku, %{hold: 0}}, state} = admit(state, [@haiku], 0)
      {{:go, @haiku, %{hold: 0}}, state} = admit(state, [@haiku], 0)

      assert {:unavailable, _state} = admit(state, [@haiku], 0, 29_999)
      assert {{:go, @haiku, %{hold: 30_000}}, _state} = admit(state, [@haiku], 0, 30_000)
      assert {{:go, @mini, %{hold: 0}}, _state} = admit(state, [@haiku, @mini], 0, 60_000)
    end

    test "holds a provider for the tokens spent past its limit, with #{inspect(max_concurrency)} concurrency" do
      state =
        state(
          limits: %{"anthropic" => [tokens_per_minute: 1_000]},
          max_concurrency: @max_concurrency
        )

      {[], state} = State.report(state, @haiku, {:ok, 2_000}, 0)
      assert {:unavailable, _state} = admit(state, [@haiku], 0, 59_999)
      assert {{:go, @haiku, %{hold: 60_000}}, _state} = admit(state, [@haiku], 0, 60_000)
    end

    test "holds a provider that answered 429 for as long as it asked, with #{inspect(max_concurrency)} concurrency" do
      state = state(max_concurrency: @max_concurrency)
      {[], state} = State.report(state, @haiku, {:limited, 5_000}, 0)
      assert {:unavailable, _state} = admit(state, [@haiku], 0, 4_999)
      assert {{:go, @haiku, %{hold: 5_000}}, _state} = admit(state, [@haiku], 0, 5_000)
    end
  end

  test "opens a model's breaker when it keeps answering 429" do
    state = state(breaker: [failures: 2, open_for: 1_000], fallbacks: %{@flash => [@glm]})
    {[], state} = State.report(state, @flash, {:limited, 0}, 0)
    {events, state} = State.report(state, @flash, {:limited, 0}, 0)

    assert events == [{[:wardrik_gateway, :breaker_opened], %{model: @flash}}]
    assert {{:go, @glm, _admission}, _state} = admit(state, [@flash, @glm], 0, 0)
  end

  test "forgets failures older than its window" do
    state = state(breaker: [failures: 2, within: 100])
    {[], state} = State.report(state, @haiku, :failed, 0)
    assert {[], _state} = State.report(state, @haiku, :failed, 500)
  end

  test "ignores a failure a retry won't fix, a parked call, and a failure while open" do
    state = state(breaker: [failures: 1])
    assert {[], ^state} = State.report(state, @haiku, :hopeless, 0)
    assert {[], ^state} = State.report(state, @haiku, :parked, 0)

    open = fail(state, @haiku, 1)
    assert {[], ^open} = State.report(open, @haiku, :failed, 0)
  end

  test "sends a call past a full model to the next one at once" do
    state = state(max_concurrency: %{@turbo => 1, @glm => 30})

    {{:go, @turbo, %{full: []}}, state} = admit(state, [@turbo, @glm, @flash], 0, 60_000)

    assert {{:go, @glm, %{hold: 0, queued: 0, full: [@turbo]}}, _state} =
             admit(state, [@turbo, @glm, @flash], 0, 60_000)
  end

  test "queues a call while every model is full, and gives a freed slot to the oldest waiter" do
    state = state(max_concurrency: %{@turbo => 1, @glm => 1})

    {{:go, @turbo, _admission}, turbo, state} = ask(state, [@turbo, @glm], 0, 60_000)
    {{:go, @glm, _admission}, glm, state} = ask(state, [@turbo, @glm], 0, 60_000)
    {:waiting, first, state} = ask(state, [@turbo, @glm], 10, 60_000)
    {:waiting, second, state} = ask(state, [@turbo, @glm], 20, 60_000)
    assert State.wake(state, 20) == 59_980

    assert {[{%{ref: ^first}, {:go, @glm, %{queued: 240, full: [@turbo]}}}], state} =
             free(state, glm, 250)

    assert {[{%{ref: ^second}, {:go, @turbo, %{queued: 280, full: []}}}], state} =
             free(state, turbo, 300)

    assert State.wake(state, 300) == nil
  end

  test "gives a freed slot to the oldest waiter it fits" do
    state = state(max_concurrency: %{@turbo => 1, @glm => 1})

    {{:go, @turbo, _admission}, _turbo, state} = ask(state, [@turbo], 0, 60_000)
    {{:go, @glm, _admission}, glm, state} = ask(state, [@glm], 0, 60_000)
    {:waiting, _older, state} = ask(state, [@turbo], 0, 60_000)
    {:waiting, younger, state} = ask(state, [@glm], 0, 60_000)

    assert {[{%{ref: ^younger}, {:go, @glm, _admission}}], _state} =
             free(state, glm, 0)
  end

  test "gives freed slots to the oldest waiters, whichever models they ask for" do
    state = state(max_per_provider: 1)
    {{:go, @turbo, _admission}, held, state} = ask(state, [@turbo], 0, 60_000)
    {:waiting, first, state} = ask(state, [@glm], 0, 60_000)
    {:waiting, second, state} = ask(state, [@turbo], 0, 60_000)
    {:waiting, third, state} = ask(state, [@glm], 0, 60_000)

    assert {[{%{ref: ^first}, _go}], state} = free(state, held, 0)
    assert {[{%{ref: ^second}, _go}], state} = free(state, first, 0)
    assert {[{%{ref: ^third}, _go}], _state} = free(state, second, 0)
  end

  test "sends a call that can wait for room past an older one that can't" do
    state =
      state(max_concurrency: %{@turbo => 1}, limits: %{"anthropic" => [requests_per_minute: 1]})

    {{:go, @turbo, _admission}, state} = admit(state, [@turbo], 0)
    {{:go, @haiku, _admission}, state} = admit(state, [@haiku], 0)

    assert {:waiting, _older, state} = ask(state, [@turbo, @haiku], 0, 1_000)

    assert {{:go, @haiku, %{hold: 60_000}}, _ref, _state} =
             ask(state, [@turbo, @haiku], 0, 90_000)
  end

  test "takes about as long to queue calls behind 10,000 as behind 100" do
    assert count_reductions(10_000) < 4 * count_reductions(100)
  end

  defp count_reductions(waiting) do
    state = state(max_per_provider: 1)
    {_answer, state} = admit(state, [@turbo], 0)
    state = queue(state, waiting)

    {:reductions, before} = Process.info(self(), :reductions)
    queue(state, 1_000)
    {:reductions, later} = Process.info(self(), :reductions)
    later - before
  end

  defp queue(state, calls) do
    Enum.reduce(1..calls, state, fn _call, state ->
      {:waiting, _ref, state} = ask(state, [@turbo], 0, 600_000)
      assert State.wake(state, 0) == 600_000
      state
    end)
  end

  test "answers a waiting call unavailable at its deadline, and one that can't wait at once" do
    state = state(max_concurrency: %{@turbo => 1})
    {{:go, @turbo, _admission}, state} = admit(state, [@turbo], 0, 60_000)

    assert {:unavailable, _state} = admit(state, [@turbo], 0)

    {:waiting, waiter, state} = ask(state, [@turbo], 0, 500)
    assert State.wake(state, 100) == 400
    assert {[], state} = State.serve(state, 499)
    assert {[{%{ref: ^waiter}, :unavailable}], state} = State.serve(state, 500)
    assert State.wake(state, 500) == nil
  end

  test "frees a slot when its holder is released, and drops a waiter that's released" do
    state = state(max_concurrency: %{@turbo => 1})
    {{:go, @turbo, _admission}, holder, state} = ask(state, [@turbo], 0, 60_000)
    {:waiting, waiter, state} = ask(state, [@turbo], 0, 60_000)

    state = State.release(state, waiter)
    assert {[], state} = free(state, holder, 0)
    assert {{:go, @turbo, _admission}, _state} = admit(state, [@turbo], 0)
    assert State.release(state, make_ref()) == state
  end

  test "never limits a model max_concurrency leaves out" do
    state = state(max_concurrency: %{@glm => 1})

    state =
      Enum.reduce(1..100, state, fn _call, state ->
        {{:go, @turbo, %{full: []}}, state} = admit(state, [@turbo, @glm], 0)
        state
      end)

    assert {{:go, @glm, _admission}, _state} = admit(state, [@glm], 0)
  end

  test "keeps calls in flight and waiting when the settings change" do
    state = state(max_concurrency: %{@turbo => 1})
    {{:go, @turbo, _admission}, state} = admit(state, [@turbo], 0, 60_000)
    {:waiting, waiter, state} = ask(state, [@turbo], 0, 60_000)

    same = State.configure(state, Settings.new!(max_concurrency: %{@turbo => 1}))
    assert {[], _state} = State.serve(same, 0)

    raised = State.configure(state, Settings.new!(max_concurrency: %{@turbo => 2}))
    assert {[{%{ref: ^waiter}, {:go, @turbo, _admission}}], _state} = State.serve(raised, 0)
  end

  test "refuses a model the catalog doesn't know, a bad limit and a bad max_concurrency" do
    for fallbacks <- [%{"nope:nope" => []}, %{@haiku => ["nope:nope"]}, %{@haiku => "x"}, []] do
      assert_raise NimbleOptions.ValidationError, fn -> Settings.new!(fallbacks: fallbacks) end
    end

    assert_raise NimbleOptions.ValidationError, fn -> Settings.new!(limits: []) end

    assert_raise NimbleOptions.ValidationError, fn ->
      Settings.new!(limits: %{"anthropic" => [requests_per_minute: 0]})
    end

    for max_concurrency <- [
          %{"nope:nope" => 1},
          %{@turbo => 0},
          %{@turbo => "1"},
          %{turbo: 1},
          []
        ] do
      assert_raise NimbleOptions.ValidationError, fn ->
        Settings.new!(max_concurrency: max_concurrency)
      end
    end
  end

  test "takes an endpoint's name as a model, and refuses a name that no endpoint has" do
    assert %{
             fallbacks: %{"proxy" => ["local", @haiku], @haiku => ["proxy"]},
             max_concurrency: %{"local" => 3}
           } =
             Settings.new!(
               endpoints: ["proxy", "local"],
               fallbacks: %{
                 "proxy" => ["local", "anthropic:claude-haiku-4-5"],
                 "anthropic:claude-haiku-4-5" => ["proxy"]
               },
               max_concurrency: %{"local" => 3}
             )

    assert_raise NimbleOptions.ValidationError, ~r/"lcoal" isn't a model/, fn ->
      Settings.new!(endpoints: ["proxy", "local"], fallbacks: %{"proxy" => ["lcoal"]})
    end
  end

  test "keys max_concurrency by the model's spec in the catalog, as fallbacks are" do
    assert %{max_concurrency: %{@haiku => 2}} =
             Settings.new!(max_concurrency: %{"anthropic:claude-haiku-4-5" => 2})
  end
end
