defmodule Wardrik.Testing.Server do
  @moduledoc """
  Stands in for Wardrik in the tests of code that calls it, such as a controller or a LiveView.

  No agent runs. Your code calls `Wardrik.Agent.ask/4` as usual, this server answers from a script, and
  the test checks which operations your code asked for. To test the agents themselves, use a
  `Wardrik.Testing.Model`. [Testing](testing.md) shows a whole test of each kind.

      setup do
        :ok = Wardrik.Testing.Server.start(:my_test)
        scope = Wardrik.Scope.new(Wardrik.Testing.Server, wardrik: :my_test, principal: "user_42")
        %{scope: scope}
      end

  ## Messages

  The test receives:

    * `{:ran, id, input}` for each operation.
    * `{:streamed, id, input}` for each stream.
    * `{:asked, {agent, conversation}, text, principal_id}` for each message.
    * `{:offered, worker, tools}` for each worker's tools.

  ## Answers

    * `:authorize` decides each operation and stream first.
    * An operation returns the protocol's example output, or `nil`.
    * The agent `missing` is never found.
    * The `:offered` agents are listed and defined, each once, parked if a conversation waits on
      a person.
    * `conversations.list` lists the conversations that messages were sent to, other than an
      agent's main one. Each is titled by its first message, and sent by whoever sent that
      message. It takes the `agent`, `sender` and `query` filters, and gives one page.
    * `agent.read` says whether the conversation waits on a person.
    * `Wardrik.Testing.Script` decides how a message is answered.
    * A stream with `"after" => "nope"` fails with `:invalid_request`.
    * Following `acme/broken` fails partway, and `acme/waiting` waits on `call_1`. Any other agent
      replies `"Re: "` and the input.
  """

  @behaviour Wardrik.Server

  alias Wardrik.Error
  alias Wardrik.Scope
  alias Wardrik.Server.Request
  alias Wardrik.Testing.Script

  @event %{
    "specversion" => "1.0",
    "id" => "1",
    "source" => "wardrik://test/agents/agt_triage",
    "agent" => "agt_triage",
    "type" => "wardrik.run.completed",
    "time" => "2026-10-28T12:00:00Z",
    "data" => %{"run" => %{"id" => "r1"}, "messages" => []}
  }

  @doc """
  Starts the server for the calling test, registering the test process as `name`.

  ## Options

    * `:authorize` - a function given each `Wardrik.Server.Request`. Returns `:ok` or
      `{:error, :forbidden | :not_found}`. Allows everything unless set.
    * `:offered` - agents, each as `{id, channels}` or `{id, channels, description}`.
  """
  @spec start(atom(), keyword()) :: :ok
  def start(name, opts \\ []) do
    opts = Keyword.validate!(opts, authorize: &allow/1, offered: [])
    state = state_name(name)

    initial = fn ->
      %{authorize: opts[:authorize], offered: opts[:offered], held: %{}, started: %{}}
    end

    ExUnit.Callbacks.start_supervised!(%{
      id: state,
      start: {Agent, :start_link, [initial, [name: state]]}
    })

    Process.register(self(), name)
    :ok
  end

  @doc "Returns the name to start `Wardrik.EventLog` under, so answers are written to logs."
  @spec events(atom()) :: atom()
  def events(name), do: Module.concat(name, Events)

  @doc """
  Offers one more agent, with its `:id`, `:channels` and any `:description`.

      :ok = Wardrik.Testing.Server.add_agent(:my_test, id: "acme/books", channels: ["chat"])
  """
  @spec add_agent(atom(), keyword()) :: :ok
  def add_agent(name, agent) do
    offered = {Keyword.fetch!(agent, :id), Keyword.fetch!(agent, :channels), agent[:description]}
    update(name, &%{&1 | offered: &1.offered ++ [offered]})
  end

  @doc "Replaces the agents offered with `offered`, each as `{id, channels}`."
  @spec offer_agents(atom(), [{String.t(), [String.t()]}]) :: :ok
  def offer_agents(name, offered), do: update(name, &%{&1 | offered: offered})

  @doc false
  @spec log(map()) :: Wardrik.EventLog.log()
  def log(input), do: {Map.fetch!(input, "agent"), input["conversation"]}

  @doc false
  @spec start_conversation(atom(), Wardrik.EventLog.log(), {String.t(), String.t()}) :: :ok
  def start_conversation(name, conversation, first),
    do: update(name, &%{&1 | started: Map.put_new(&1.started, conversation, first)})

  @doc false
  @spec hold(atom(), Wardrik.EventLog.log(), {String.t(), [map()]}) :: :ok
  def hold(name, conversation, held),
    do: update(name, &%{&1 | held: Map.put(&1.held, conversation, held)})

  @doc false
  @spec tell(atom(), term()) :: :ok
  def tell(name, message) do
    with pid when is_pid(pid) <- Process.whereis(name), do: send(pid, message)
    :ok
  end

  @impl Wardrik.Server
  def run(%Request{scope: %Scope{wardrik: name} = scope, operation: id, input: input} = request) do
    tell(name, {:ran, id, input})

    with :ok <- authorize(request), do: answer(scope, id, input)
  end

  @impl Wardrik.Server
  def stream(%Request{scope: %Scope{wardrik: name}, operation: id, input: input} = request) do
    tell(name, {:streamed, id, input})

    with :ok <- authorize(request), do: handle_stream(input)
  end

  defp handle_stream(%{"after" => "nope"}),
    do: {:error, Error.new(:invalid_request, "That cursor doesn't read.")}

  defp handle_stream(_input),
    do: {:ok, Stream.concat([{@event, "cursor-1"}], Stream.repeatedly(&quiet/0))}

  defp authorize(%Request{scope: %Scope{wardrik: name}} = request) do
    case state(name).authorize.(request) do
      :ok -> :ok
      {:error, :forbidden} -> {:error, Error.new(:forbidden, "You may not do that.")}
      {:error, :not_found} -> {:error, Error.new(:not_found, "There's nothing here.")}
    end
  end

  defp allow(_request), do: :ok

  @impl Wardrik.Server
  def follow(%{agent: "acme/broken"}, _opts), do: [{:text, "Half"}, {:failed, :boom}]

  def follow(%{agent: "acme/waiting"}, _opts),
    do: [
      {:waiting,
       [%Wardrik.Interrupt{id: "call_1", reason: :tool_approval, agent: "acme/waiting"}]}
    ]

  def follow(%{input: input}, _opts),
    do: [
      {:text, "Re: "},
      {:text, input},
      {:done, %Wardrik.Reply{message: "m1", run: "r1", text: "Re: " <> input}}
    ]

  @impl Wardrik.Server
  def offer(%Wardrik.Server.Offer{scope: %Scope{wardrik: name}, tools: tools}) do
    tell(name, {:offered, self(), tools})
    :ok
  end

  @impl Wardrik.Server
  def answer({caller, ref}, message) do
    send(caller, {ref, message})
    :ok
  end

  defp listed?(input, {agent, sender, title}) do
    query =
      input
      |> Map.get("query", "")
      |> String.downcase()

    titled = String.downcase(title)

    Map.get(input, "agent", agent) == agent and Map.get(input, "sender", sender) == sender and
      String.contains?(titled, query)
  end

  defp pick_status(held, agent) do
    statuses = for {{^agent, _conversation}, {status, _interrupts}} <- held, do: status
    if "parked" in statuses, do: "parked", else: "idle"
  end

  defp answer(_scope, _id, %{"agent" => "missing" = agent}),
    do: {:error, Error.new(:not_found, "There's no agent #{agent}.")}

  defp answer(%Scope{wardrik: name}, "agents.list", _input) do
    %{offered: offered, held: held} = state(name)

    agents =
      for {id, channels, description} <- Enum.map(offered, &describe_offered/1),
          do: %{
            "id" => id,
            "status" => pick_status(held, id),
            "channels" => channels,
            "description" => description
          }

    {:ok, %{"agents" => agents}}
  end

  defp answer(%Scope{wardrik: name}, "conversations.list", input) do
    %{held: held, started: started} = state(name)
    now = DateTime.to_iso8601(DateTime.utc_now())
    keys = Map.keys(started) ++ Map.keys(held)
    logs = Enum.uniq(keys)

    conversations =
      for {agent, id} = log <- logs,
          id != nil,
          {sender, title} <- [Map.get(started, log, {nil, id})],
          {status, interrupts} <- [Map.get(held, log, {"idle", []})],
          listed?(input, {agent, sender, title}),
          do: %{
            "agent" => agent,
            "id" => id,
            "title" => title,
            "sender" => %{"id" => sender},
            "started_at" => now,
            "last_message_at" => now,
            "status" => status,
            "waiting" => length(interrupts)
          }

    {:ok, %{"conversations" => conversations, "next" => nil}}
  end

  defp answer(%Scope{wardrik: name}, "agent.definition", %{"agent" => agent}) do
    name
    |> state()
    |> Map.fetch!(:offered)
    |> List.keyfind(agent, 0)
    |> define(agent)
  end

  defp answer(%Scope{wardrik: name}, "agent.read", input) do
    {agent, conversation} = log = log(input)
    {status, interrupts} = Map.get(state(name).held, log, {"idle", []})

    read = %{"agent" => %{"id" => agent}, "status" => status, "pending" => 0}
    held = %{"interrupts" => interrupts, "conversation" => conversation}
    {:ok, Map.merge(read, Map.reject(held, fn {_key, value} -> value == nil end))}
  end

  defp answer(scope, "agent.ask", input), do: Script.ask(scope, input)

  defp answer(scope, id, input) when id in ["agent.approve", "agent.deny"],
    do: Script.decide(scope, id, input)

  defp answer(scope, "agent.cancel", input), do: Script.cancel(scope, input)

  defp answer(_scope, id, _input) do
    case WardrikProtocol.operation(id).output do
      %{"examples" => [example | _rest]} -> {:ok, example}
      _none -> {:ok, nil}
    end
  end

  defp define(nil, agent), do: {:error, Error.new(:not_found, "There's no agent #{agent}.")}

  defp define(offered, _agent) do
    {_id, channels, description} = describe_offered(offered)
    definition = %{"model" => "m", "channels" => channels, "description" => description}
    {:ok, %{"definition" => definition, "missing" => []}}
  end

  defp describe_offered({id, channels}), do: {id, channels, "Answers #{id}."}
  defp describe_offered({id, channels, nil}), do: {id, channels, "Answers #{id}."}
  defp describe_offered({_id, _channels, _description} = offered), do: offered

  defp quiet do
    receive do
      :never -> :never
    end
  end

  defp state(name) do
    name
    |> state_name()
    |> Agent.get(& &1)
  end

  defp update(name, change) do
    name
    |> state_name()
    |> Agent.update(change)
  end

  defp state_name(name), do: Module.concat(name, Wardrik.Testing)
end
