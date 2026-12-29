defmodule Wardrik.Chat do
  @moduledoc """
  Connects your agents to chat apps, such as Slack, so that people can talk to an agent in a channel or
  a direct message.

  Each connection is called a channel. It has an adapter, such as `WardrikSlack`, and a module that says
  which user of your app each chat member is: see `Wardrik.Chat.Identities`. After that, a chat message
  is the same as a message from your own app, and the same `Wardrik.Authorizer` and `Wardrik.Policy`
  apply.

  [Chat apps](chat.md) sets up a first channel. Channels go in Wardrik's `:channels` option:

      config :my_app, MyApp.AgentRuntime,
        channels: [
          slack:
            {WardrikSlack,
             token: "xoxb-...",
             signing_secret: "...",
             owner: "acme",
             identities: {MyApp.ChatMembers, []}}
        ]

  ## Options

  Every channel takes these. Its adapter reads the rest.

  #{NimbleOptions.docs(Wardrik.Chat.Channel.schema())}

  Give either `:token` and `:owner`, or `:installations`. The name is lower-case letters, digits
  and `-`, starting with a letter. Raises on start otherwise.

  ## Writing an adapter

  An adapter speaks one chat app's protocol. It does `use Wardrik.Chat`, takes requests in
  `c:Wardrik.Channel.request/2`, and posts in `c:deliver/2`:

      defmodule MyChat do
        use Wardrik.Chat

        @impl Wardrik.Channel
        def request(%{path: "events", body: body}, opts) do
          channel = Wardrik.Chat.channel(__MODULE__, opts)
          event = JSON.decode!(body)

          with {:ok, workspace} <- Wardrik.Chat.workspace(channel, event["team"]) do
            Wardrik.Chat.answer_inbound(workspace, %Wardrik.Chat.Inbound{
              room: event["room"],
              id: event["id"],
              sender: %Wardrik.Chat.Member{id: event["user"]},
              text: event["text"],
              mentioned?: event["mentioned"]
            })
          end

          %{status: 200, headers: %{}, body: ""}
        end

        @impl Wardrik.Chat
        def deliver(%Wardrik.Chat.Outbound{} = outbound, channel) do
          # Post outbound.body in outbound.room, in outbound.thread
          :ok
        end
      end

    * Pass each approve or deny button press to `decide/2`.
    * When `deliver/2` posts a notice, call `Wardrik.Chat.Rooms.start/2` with the notice and the
      room and message it posted in. Replies to the notice then go to the notice's agent.
    * `use Wardrik.Chat` defines `child_spec/1`, `c:children/1` and
      `c:Wardrik.Channel.notify/2`. Each can be overridden.
  """

  alias Wardrik.Channel.Installation
  alias Wardrik.Chat.Answer
  alias Wardrik.Chat.Binding
  alias Wardrik.Chat.Channel
  alias Wardrik.Chat.Inbound
  alias Wardrik.Chat.Outbound
  alias Wardrik.Chat.Rating
  alias Wardrik.Chat.Replies
  alias Wardrik.Chat.Rooms
  alias Wardrik.Chat.Thread
  alias Wardrik.Chat.Workspace
  alias Wardrik.Error
  alias Wardrik.EventLog.Encoder.Value

  @doc """
  Posts `outbound` in its thread. `{:ok, progress}` names the message a run's progress is shown
  in, for its later posts. `{:skip, why}` declines it, for example when its thread already shows a
  notice. An error has it tried again later, except for progress, which the next post brings up to
  date.
  """
  @callback deliver(Outbound.t(), Channel.t()) ::
              :ok | {:ok, String.t()} | {:skip, String.t()} | {:error, term()}

  @doc "Returns extra children to run, such as a connection to the chat app. `[]` by default."
  @callback children(Channel.t()) :: [Supervisor.child_spec() | {module(), term()}]

  @doc "Returns the URL where someone adds the chat app to their workspace."
  @callback install_url(Wardrik.Chat.Install.t(), Channel.t()) ::
              {:ok, String.t()} | {:error, String.t()}

  @doc """
  Finishes adding the chat app from the redirect's `query`. Returns the installation and where
  to send the person next.
  """
  @callback complete_install(Wardrik.Chat.Install.t(), Channel.t()) ::
              {:ok, Installation.t(), String.t() | nil} | {:error, String.t()}

  @doc "Removes the chat app from `workspace`, where the chat app allows it."
  @callback uninstall(workspace :: String.t(), Channel.t()) :: :ok | {:error, String.t()}

  @optional_callbacks install_url: 2, complete_install: 2, uninstall: 2

  defmacro __using__(_opts) do
    quote do
      @behaviour Wardrik.Chat
      @behaviour Wardrik.Channel

      @impl Wardrik.Channel
      def child_spec(opts) do
        %{
          id: __MODULE__,
          start: {Wardrik.Chat.Supervisor, :start_link, [{__MODULE__, opts}]},
          type: :supervisor
        }
      end

      @impl Wardrik.Chat
      def children(_channel), do: []

      @impl Wardrik.Channel
      def notify(notification, opts), do: Wardrik.Chat.notify(__MODULE__, notification, opts)

      defoverridable child_spec: 1, children: 1, notify: 2
    end
  end

  @doc """
  Posts a `Wardrik.Channel.Notification` through `adapter`, in its workspace.

  Returns `{:skip, why}` if the channel isn't added to that workspace.
  """
  @spec notify(module(), Wardrik.Channel.Notification.t(), keyword()) ::
          :ok | {:skip, String.t()} | {:error, term()}
  def notify(
        adapter,
        %Wardrik.Channel.Notification{workspace: workspace, room: room, notice: notice},
        opts
      ) do
    channel = Channel.new(adapter, opts)

    case Channel.installation(channel, workspace) do
      {:ok, installation} ->
        adapter.deliver(
          %Outbound{installation: installation, room: room, thread: nil, body: {:notice, notice}},
          channel
        )

      :error ->
        {:skip, "but #{channel.name} isn't added to the workspace #{workspace}"}
    end
  end

  @doc "Returns `adapter`'s channel, built from the options Wardrik passes it."
  @spec channel(module(), keyword()) :: Channel.t()
  def channel(adapter, opts), do: Channel.new(adapter, opts)

  @doc "Returns the channel in workspace `id`, or `:error` if it isn't added there."
  @spec workspace(Channel.t(), String.t()) :: {:ok, Workspace.t()} | :error
  def workspace(channel, id), do: Workspace.new(channel, id)

  @doc """
  Sends `inbound` to the agent that answers it, and posts the agent's reply in the thread.

  An agent answers a message that mentions the bot, any message in a room that answers every
  message, a reply in a thread an agent answers in, and every direct message. Each thread is its
  own conversation.

    * A reply in a thread goes to the agent that answers the thread. That's the agent that posted
      the notice the thread starts with, or the agent that answered the thread last.
    * The room's agent answers everything else, and replies from a member who can't read the
      thread's agent. That's the agent the channel's `:agents` names for the room, or else the
      agent the room is bound to. See `Wardrik.Chat.Agents`.
    * The first reply to a notice is sent with the notice quoted. An `inbound` with a `:parent` is
      sent with the parent quoted.

  Returns:

    * `{:asked, {agent, conversation}}` - asked.
    * `:ignored` - no agent answers it.
    * `{:error, message}` - to tell the sender, for example when your app doesn't know them.
  """
  @spec answer_inbound(Workspace.t(), Inbound.t()) ::
          {:asked, {String.t(), String.t()}} | :ignored | {:error, String.t()}
  def answer_inbound(%Workspace{} = workspace, %Inbound{} = inbound) do
    started = get_thread(workspace, inbound)
    binding = if inbound.direct?, do: nil, else: Rooms.get(workspace, inbound.room)

    if answers?(binding, started, inbound) do
      with {:ok, scope} <- Workspace.member_scope(workspace, inbound.sender),
           {:ok, agent} <- choose_agent(workspace, scope, {binding, started}, inbound) do
        ask(workspace, scope, agent, inbound, started)
      end
    else
      :ignored
    end
  end

  defp get_thread(_workspace, %Inbound{thread: nil}), do: nil

  defp get_thread(workspace, inbound),
    do: Rooms.get_thread(workspace, room: inbound.room, thread: inbound.thread)

  defp answers?(_binding, _started, %Inbound{direct?: true}), do: true
  defp answers?(_binding, _started, %Inbound{mentioned?: true}), do: true
  defp answers?(%Binding{answers: :everything}, _started, _inbound), do: true
  defp answers?(_binding, started, _inbound), do: started != nil

  defp choose_agent(workspace, scope, {binding, %Thread{agent: agent}}, inbound)
       when is_binary(agent) do
    case Wardrik.Agent.read(scope, agent) do
      {:ok, _read} -> {:ok, agent}
      {:error, _hidden} -> find_room_agent(workspace, binding, inbound)
    end
  end

  defp choose_agent(workspace, _scope, {binding, _started}, inbound),
    do: find_room_agent(workspace, binding, inbound)

  defp find_room_agent(workspace, binding, %Inbound{} = inbound) do
    found =
      Workspace.find_agent(workspace,
        room: inbound.room,
        direct?: inbound.direct?,
        member: inbound.sender
      )

    case found do
      :default -> find_bound_agent(binding, inbound)
      found -> found
    end
  end

  defp find_bound_agent(_binding, %Inbound{direct?: true}),
    do: {:error, "No agent answers direct messages here."}

  defp find_bound_agent(%Binding{agent: agent}, _inbound), do: {:ok, agent}
  defp find_bound_agent(nil, _inbound), do: :ignored

  defp ask(workspace, scope, agent, %Inbound{room: room} = inbound, started) do
    thread = inbound.thread || inbound.id
    conversation = Workspace.conversation(workspace, room: room, thread: thread)
    held = [room: room, agent: agent, conversation: conversation]

    with :ok <- Rooms.start(workspace, room: room, thread: thread, agent: agent),
         :ok <- Replies.follow(workspace, held ++ [message: inbound.id, asker: inbound.sender.id]),
         waiting? = waiting?(scope, agent, conversation),
         {:ok, _message} <-
           Wardrik.Agent.ask(
             scope,
             agent,
             build_message(agent, started, inbound),
             conversation: conversation
           ) do
      if waiting?, do: Replies.remind(workspace, held)
      {:asked, {agent, conversation}}
    else
      {:error, error} -> {:error, explain_refusal(error)}
    end
  end

  defp explain_refusal(%Error{type: type}) when type in [:forbidden, :not_found],
    do: "You can't use this agent, or it was removed. Ask an admin to give you access to it."

  defp explain_refusal(%Error{message: message}), do: message

  defp build_message(_agent, _started, %Inbound{action: %{} = action} = inbound),
    do:
      put_data_model(
        [action: action, id: inbound.id, private: inbound.direct?],
        inbound.data_model
      )

  defp build_message(agent, started, inbound),
    do: [
      content: prepend_quote(agent, started, inbound),
      id: inbound.id,
      private: inbound.direct?
    ]

  defp put_data_model(message, nil), do: message
  defp put_data_model(message, data_model), do: message ++ [data_model: data_model]

  defp prepend_quote(agent, %Thread{agent: from, notice: %{} = notice}, inbound) do
    "This message replies to #{describe_notice(agent, from, notice)}. The notice said:\n" <>
      quote_lines(notice.text) <> "\n\n" <> inbound.text
  end

  defp prepend_quote(_agent, _started, %Inbound{parent: nil, text: text}), do: text

  defp prepend_quote(_agent, _started, %Inbound{parent: parent, text: text}),
    do:
      "This message replies to an earlier message, which said:\n" <>
        quote_lines(parent) <> "\n\n" <> text

  defp describe_notice(agent, agent, notice),
    do: "a notice you sent from #{describe_conversation("your", notice.conversation)}"

  defp describe_notice(_agent, from, notice),
    do:
      "a notice that #{label_agent(notice.name, from)} sent from " <>
        describe_conversation("its", notice.conversation)

  defp label_agent(nil, agent), do: agent
  defp label_agent(name, agent), do: "#{name} (#{agent})"

  defp describe_conversation(whose, nil), do: "#{whose} main conversation"
  defp describe_conversation(whose, conversation), do: "#{whose} conversation #{conversation}"

  defp quote_lines(text),
    do:
      text
      |> String.split("\n")
      |> Enum.map_join("\n", &("> " <> &1))

  defp waiting?(scope, agent, conversation),
    do:
      match?(
        {:ok, %Wardrik.Agent{status: :parked}},
        Wardrik.Agent.read(scope, agent, conversation: conversation)
      )

  @doc """
  Approves or denies a call the agent waits on, on behalf of the member who pressed the button.

      Wardrik.Chat.decide(workspace, %Wardrik.Chat.Answer{
        member: member,
        agent: "agt_01JF8X5RQ2",
        conversation: "slack.T0123.C024BE91L.1696.1234",
        interrupt: "int_1",
        decision: {:approve, "Looks fine."}
      })
      #=> {:ok, %Wardrik.Decision{}}

  Build the `Wardrik.Chat.Answer` from what the adapter put on the button. Returns
  `{:error, message}` to tell the member, such as the channel's `:deciding` message if refused.
  """
  @spec decide(Workspace.t(), Answer.t()) :: {:ok, Wardrik.Decision.t()} | {:error, String.t()}
  def decide(workspace, %Answer{decision: decision} = answer) do
    with {:ok, scope} <- Workspace.deciding_scope(workspace, answer),
         do: handle_decide(workspace, answer(scope, answer, decision))
  end

  defp call(%Answer{agent: agent, interrupt: interrupt, conversation: conversation}),
    do: [agent: agent, interrupt: interrupt] ++ give(:conversation, conversation)

  defp handle_decide(_workspace, {:ok, [decision]}), do: {:ok, decision}

  defp handle_decide(workspace, {:error, %Error{type: type}})
       when type in [:forbidden, :not_found],
       do: {:error, workspace.channel.deciding}

  defp handle_decide(_workspace, {:error, %Error{message: message}}), do: {:error, message}

  defp answer(scope, answer, {:approve, note}) do
    approval = call(answer) ++ give(:note, note) ++ give(:phrase, answer.phrase)
    Wardrik.Agent.approve(scope, approval)
  end

  defp answer(scope, answer, {:deny, reason}),
    do: Wardrik.Agent.deny(scope, call(answer) ++ give(:reason, reason))

  defp give(_key, nil), do: []
  defp give(key, value), do: [{key, value}]

  @doc """
  Stops the run under way in `:thread` of `:room` on behalf of `member`, for example when they
  press a chat app's Stop button. The run's thread is told it stopped.

      Wardrik.Chat.stop(workspace, member, room: "D024BE91L", thread: "1696.1234")
      #=> :ok

  Your authorizer decides with who asked for the run in the scope's context under `:asked_by`.
  Returns `:not_running` if the thread has no run under way, or `{:error, message}` to tell the
  member why they may not stop it.
  """
  @spec stop(Workspace.t(), Wardrik.Chat.Member.t(), room: String.t(), thread: String.t()) ::
          :ok | :not_running | {:error, String.t()}
  def stop(workspace, member, opts) do
    room = Keyword.fetch!(opts, :room)

    conversation =
      Workspace.conversation(workspace, room: room, thread: Keyword.fetch!(opts, :thread))

    with {:ok, run} <- Replies.find_run(workspace, room: room, conversation: conversation),
         {:ok, scope} <- Workspace.member_scope(workspace, member, asked_by: run.asked_by) do
      scope
      |> Wardrik.Agent.cancel(run.agent, conversation: conversation)
      |> handle_stop()
    else
      :error -> :not_running
      {:error, why} -> {:error, why}
    end
  end

  defp handle_stop(:ok), do: :ok

  defp handle_stop({:error, %Error{type: type}}) when type in [:forbidden, :not_found],
    do: {:error, "Only whoever asked may stop it."}

  defp handle_stop({:error, %Error{message: message}}), do: {:error, message}

  @doc """
  Returns the prompts to suggest to `member` as they start a conversation, from the channel's
  `:prompts`.

      Wardrik.Chat.suggest_prompts(workspace, %Wardrik.Chat.Member{id: "U024BE7LH"})
      #=> ["What can you do?", "What did you work on today?", ...]
  """
  @spec suggest_prompts(Workspace.t(), Wardrik.Chat.Member.t()) :: [String.t()]
  def suggest_prompts(%Workspace{channel: channel, installation: installation}, member) do
    {module, opts} = channel.prompts

    request = %Wardrik.Chat.Prompts.Request{
      channel: channel.name,
      workspace: installation.workspace,
      member: member.id
    }

    module.suggest(request, opts)
  end

  @doc """
  Records a member's rating of a run's answer as a `wardrik.run.rated` event in the conversation's
  log.

      Wardrik.Chat.rate(workspace, %Wardrik.Chat.Rating{
        member: member,
        agent: "agt_01JF8X5RQ2",
        conversation: "slack.T0123.C024BE91L.1696.1234",
        run: "a1b2c3",
        rating: :negative
      })
      #=> :ok

  A member may rate a conversation they may read. Returns `{:error, message}` to tell them
  otherwise. Ratings are kept for later review, such as evaluations; the agent isn't told.
  """
  @spec rate(Workspace.t(), Rating.t()) :: :ok | {:error, String.t()}
  def rate(%Workspace{channel: channel} = workspace, %Rating{} = rating) do
    with {:ok, scope} <- Workspace.member_scope(workspace, rating.member),
         {:ok, _read} <- read_rated(scope, rating) do
      data = %{
        "run" => %{"id" => rating.run},
        "rating" => Atom.to_string(rating.rating),
        "rated_by" => Value.principal(scope.principal)
      }

      log = {rating.agent, rating.conversation}
      Wardrik.EventLog.append(channel.events, log, {"run.rated", "runs/" <> rating.run, data})
    end
  end

  defp read_rated(scope, %Rating{agent: agent, conversation: conversation}) do
    case Wardrik.Agent.read(scope, agent, give(:conversation, conversation)) do
      {:ok, read} -> {:ok, read}
      {:error, _refused} -> {:error, "You may not rate this agent's answers."}
    end
  end
end
