defmodule Wardrik.DigestTest do
  use ExUnit.Case, async: true

  import Wardrik.Test.LLM
  import Wardrik.Test.Wardrik

  alias Wardrik.Operations.Conversations
  alias Wardrik.Operations.Lifecycle
  alias Wardrik.Workspace.Agents
  alias Wardrik.Workspace.File
  alias Wardrik.Workspace.Files

  @moduletag :capture_log

  @model "anthropic:claude-haiku-4-5"
  @agent "acme/triage"

  defmodule Outside do
    @moduledoc "Labels each message a person sends `outside`."
    @behaviour Wardrik.Middleware

    @impl true
    def call(%Wardrik.Context{step: :turn, messages: messages} = context, next, _opts),
      do: next.(%{context | messages: Enum.map(messages, &label/1)})

    def call(context, next, _opts), do: next.(context)

    defp label(%{role: :user} = message),
      do: %{message | metadata: Map.put(message.metadata, :labels, ["outside"])}

    defp label(message), do: message
  end

  setup context do
    {fake, endpoints} = Wardrik.Test.Model.start()
    store_name = :"store #{context.test}"
    store = Wardrik.Test.Store.new(store_name)

    wardrik =
      Wardrik.new(
        authorizer: {Wardrik.Test.Allow, []},
        resolver: {Wardrik.Test.Owned, :"wardrik #{context.test}"},
        name: :"wardrik #{context.test}",
        store: store,
        idle_timeout: 0.05,
        middleware: Map.get(context, :middleware, []),
        endpoints: endpoints
      )

    start_supervised!({Wardrik.Store, store})
    start_supervised!({Wardrik, wardrik})
    event_log = Wardrik.events(wardrik)
    :ok = Wardrik.EventLog.subscribe(event_log, :all)
    test = self()

    Wardrik.Testing.Model.answer(fake, fn request ->
      messages = Wardrik.Testing.Model.messages(request)

      if digest?(messages) do
        send(test, {:digesting, messages})
        put_usage(answer("Asked about tea."))
      else
        answer("Tea.")
      end
    end)

    %{wardrik: wardrik, scope: owner(wardrik), fake: fake}
  end

  defp digest?(messages), do: read_last(messages) =~ ~r/\AWrite a digest/

  defp read_last(messages) do
    %{content: [%{text: text} | _rest]} = List.last(messages)
    text
  end

  defp put_usage(response), do: %{response | usage: %{input_tokens: 40, output_tokens: 10}}

  defp define(%{scope: scope} = cx, definition) do
    run!(scope, "agent.define", Map.merge(%{"agent" => @agent, "model" => @model}, definition))
    asleep(cx)
  end

  defp asleep(%{wardrik: wardrik}) do
    case Wardrik.Operations.Running.whereis(wardrik, @agent) do
      nil ->
        :ok

      pid ->
        ref = Process.monitor(pid)
        assert_receive {:DOWN, ^ref, :process, _pid, _reason}, 5_000
    end
  end

  # Asks the sleeping agent, and waits for it to sleep again.
  defp ask(%{scope: scope} = cx, text) do
    ask!(scope, %{"agent" => @agent, "content" => text})
    until("wardrik.run.completed")
    asleep(cx)
  end

  defp digest(wardrik), do: Wardrik.Digest.read(wardrik, {@agent, nil})

  defp labels(wardrik) do
    place = [tree: "digests/acme%2Ftriage/shared", path: "@main.md"]
    {:ok, file, _version} = Files.read(wardrik.store, place)
    {file.by, file.labels}
  end

  @tag middleware: [Outside]
  test "writes a digest before the agent sleeps, with the labels and spend of what it read",
       %{scope: scope, wardrik: wardrik} = cx do
    define(cx, %{"tools" => ["files"]})
    refute_received {:digesting, _messages}
    assert digest(wardrik) == nil

    ask(cx, "Which tea?")
    assert_received {:digesting, [%{role: :user}, %{role: :assistant}, %{role: :user}]}
    assert labels(wardrik) == {@agent, ["outside"]}

    assert digest(wardrik) =~
             ~r/\A---\nconversation: agent\nupdated: .+\nthrough: \S+\n---\n\nAsked about tea.\n\z/

    assert %{"tokens" => 50} = Wardrik.Spending.today(wardrik, @agent)

    assert %{"events" => events} = run!(scope, "audit.list", %{})

    assert %{"data" => %{"file" => %{"path" => "digests/shared/@main.md"}}} =
             Enum.find(events, &(&1["type"] == "wardrik.file.written"))
  end

  test "folds what came since into the digest so far, and writes nothing without it",
       %{scope: scope} = cx do
    define(cx, %{"tools" => ["files"]})
    ask(cx, "Which tea?")
    assert_received {:digesting, _messages}

    ask(cx, "And milk?")
    assert_received {:digesting, messages}
    assert [_tea, _answer, asked, %{role: :assistant}, _request] = messages
    assert [%{text: "And milk?"} | _sent] = asked.content

    assert read_last(messages) =~
             "\n\nYour digest of this conversation so far:\n\nAsked about tea."

    run!(scope, "agent.spawn", %{"agent" => @agent})
    asleep(cx)
    refute_received {:digesting, _messages}
  end

  test "lets the agent sleep when its digest fails, is off, or has no files to go in",
       %{wardrik: wardrik} = cx do
    define(cx, %{"tools" => ["files"]})

    Wardrik.Testing.Model.answer(cx.fake, fn request ->
      messages = Wardrik.Testing.Model.messages(request)
      if digest?(messages), do: {:status, 400}, else: answer("Tea.")
    end)

    ask(cx, "Which tea?")
    assert digest(wardrik) == nil

    for definition <- [%{"tools" => ["files"], "digest" => false}, %{}] do
      define(cx, definition)
      ask(cx, "Which tea?")
      assert digest(wardrik) == nil
    end
  end

  defp person(wardrik, id), do: Wardrik.as(wardrik, %Wardrik.Principal{id: id})

  defp start(scope, id, input \\ %{}) do
    asked = Map.merge(%{"agent" => @agent, "conversation" => id, "content" => "Hi."}, input)
    ask!(scope, asked)
    until("wardrik.run.completed")

    assert_receive {Wardrik.EventLog, {@agent, ^id}, %{"type" => "wardrik.agent.stopped"}},
                   5_000
  end

  defp call(wardrik, conversation, tool, args) do
    opts = [
      store: wardrik.store,
      tree: Agents.tree(@agent),
      mounts: {Wardrik.Digest, wardrik: wardrik.name, agent: @agent}
    ]

    context = Wardrik.Context.new(agent_id: @agent, conversation: conversation)
    tools = Wardrik.Workspace.tools(context, opts)
    %{run: run} = Enum.find(tools, &(&1.name == tool))
    {:ok, answer} = run.(args, context)
    answer
  end

  defp list_seen(wardrik, conversation) do
    listed = call(wardrik, conversation, "list_files", %{})
    paths = Enum.map(listed.files, & &1.path)

    found = call(wardrik, conversation, "search_files", %{pattern: "tea"})
    hits = call(wardrik, conversation, "search_memory", %{"query" => "tea"}).hits
    seen = MapSet.new(paths)
    assert MapSet.new(found.matches, & &1.path) == seen
    assert MapSet.new(hits, & &1["path"]) == seen

    Enum.sort(paths)
  end

  test "shows a private conversation's digest only to the same person's private conversations",
       %{wardrik: wardrik} = cx do
    define(cx, %{"tools" => ["files"]})
    ana = person(wardrik, "acme/@ana")
    ben = person(wardrik, "acme/@ben")
    ask(cx, "Which tea?")
    start(ana, "ana 1")
    start(ana, "ana 2")
    start(ben, "ben 1")
    room = Wardrik.as(wardrik, maria(), actor: {:channel, "slack"})
    start(room, "room 1")

    shared = ["digests/shared/@main.md", "digests/shared/room+1.md"]
    hers = ["digests/private/ana+1.md", "digests/private/ana+2.md"]

    assert list_seen(wardrik, "ana 1") == hers ++ shared
    assert list_seen(wardrik, "ben 1") == ["digests/private/ben+1.md" | shared]
    assert list_seen(wardrik, "room 1") == shared
    assert list_seen(wardrik, nil) == shared

    read = %{path: "digests/private/ana+1.md"}
    assert %{ok: true, content: content} = call(wardrik, "ana 2", "read_file", read)
    assert content =~ "Asked about tea."

    for conversation <- ["ben 1", "room 1", nil] do
      assert %{error: %{code: :not_found}} = call(wardrik, conversation, "read_file", read)
    end

    assert %{error: %{code: :read_only}} = call(wardrik, "ana 2", "delete_file", read)

    assert %{"files" => []} = run!(cx.scope, "agent.files", %{"agent" => @agent})
  end

  test "is deleted when its conversation is cleared or forgotten, and leaves the others",
       %{wardrik: wardrik, scope: scope} = cx do
    define(cx, %{"tools" => ["files"]})
    ask(cx, "Which tea?")
    for id <- ["order 42", "order 43", "agent"], do: start(scope, id)

    assert :ok = Lifecycle.forget_conversation(wardrik, {@agent, "order 42"})
    assert :ok = Lifecycle.forget_conversation(wardrik, {@agent, "order 42"})
    run!(scope, "agent.clear", %{"agent" => @agent, "conversation" => "order 43"})
    assert list_kept(wardrik) == [nil, "agent"]

    run!(scope, "agent.clear", %{"agent" => @agent})
    assert list_kept(wardrik) == ["agent"]

    assert :ok = Lifecycle.forget_agent(wardrik, @agent)
    assert Files.list_paths(wardrik.store, "digests/") == []
  end

  defp list_kept(wardrik) do
    for id <- [nil, "agent", "order 42", "order 43"],
        Wardrik.Digest.read(wardrik, {@agent, id}) != nil,
        do: id
  end

  defp put_old(wardrik, name, content, at \\ DateTime.utc_now()) do
    tree = Agents.tree(@agent)
    file = %File{content: content, by: @agent, at: at, labels: ["outside"]}
    place = [tree: tree, path: "digests/" <> name]
    {:ok, _version} = Files.write(wardrik.store, [file: file, version: nil] ++ place)
  end

  defp record(wardrik, id, sender) do
    data = %{"sender" => %{"id" => sender}, "message" => %{"parts" => []}}
    :ok = Conversations.start(wardrik, {@agent, id}, data)
  end

  defp old(text), do: "---\nconversation: c\nthrough: msg_1\n---\n\n" <> text <> "\n"

  test "moves what earlier releases kept in the workspace, and deletes what nobody owns",
       %{wardrik: wardrik} do
    record(wardrik, "ana 1", "acme/@ana")
    put_old(wardrik, "ana+1.md", old("Ana's tea."))
    put_old(wardrik, "agent.md", old("Main tea."))
    put_old(wardrik, "forgotten.md", old("Nobody's tea."))
    put_old(wardrik, "mine.md", "A note that a person wrote.")
    put_old(wardrik, "100%zz.md", old("A name that no conversation has."))

    assert :ok = Wardrik.Digest.move_files(wardrik)
    assert :ok = Wardrik.Digest.move_files(wardrik)

    assert Files.paths(wardrik.store, Agents.tree(@agent)) ==
             ["digests/mine.md"]

    assert Wardrik.Digest.read(wardrik, {@agent, "ana 1"}) =~ "Ana's tea."
    assert Wardrik.Digest.read(wardrik, {@agent, nil}) =~ "Main tea."

    moved = Files.list_paths(wardrik.store, "digests/")

    assert MapSet.new(moved) ==
             MapSet.new([
               {"digests/acme%2Ftriage/private/acme%2F%40ana", "ana+1.md"},
               {"digests/acme%2Ftriage/shared", "@main.md"}
             ])

    put_old(wardrik, "ana+1.md", old("Older tea."), ~U[2026-01-01 00:00:00Z])
    assert :ok = Wardrik.Digest.move_files(wardrik)
    assert Wardrik.Digest.read(wardrik, {@agent, "ana 1"}) =~ "Ana's tea."

    put_old(wardrik, "ana+1.md", old("Newer tea."))
    assert :ok = Wardrik.Digest.move_files(wardrik)
    assert Wardrik.Digest.read(wardrik, {@agent, "ana 1"}) =~ "Newer tea."

    record(wardrik, "agent", "acme/@ana")
    put_old(wardrik, "agent.md", old("Whose tea?"))
    assert :ok = Wardrik.Digest.move_files(wardrik)
    assert Wardrik.Digest.read(wardrik, {@agent, "agent"}) == nil
    assert Wardrik.Digest.read(wardrik, {@agent, nil}) =~ "Main tea."

    assert Files.paths(wardrik.store, Agents.tree(@agent)) == [
             "digests/mine.md"
           ]
  end
end
