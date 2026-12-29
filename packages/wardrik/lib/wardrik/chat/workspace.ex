defmodule Wardrik.Chat.Workspace do
  @moduledoc """
  A channel in one workspace it's added to, such as one Slack workspace. Adapters get one with
  `Wardrik.Chat.workspace/2`.

  [Chat apps](chat.md) introduces chat apps and workspaces.

  A member's scope, which your `Wardrik.Authorizer` sees, has:

    * `principal` - who `Wardrik.Chat.Identities` says the member is.
    * `actor` - `{:channel, name}`.
    * `context.installation` - `%{owner: owner, workspace: workspace}`.
    * `context.asked_by` - when deciding, the ID of who asked, where known.
  """

  alias Wardrik.Channel.Installation
  alias Wardrik.Chat.Agents
  alias Wardrik.Chat.Answer
  alias Wardrik.Chat.Channel
  alias Wardrik.Chat.Member
  alias Wardrik.Chat.Offer
  alias Wardrik.Principal

  @enforce_keys [:channel, :installation]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{channel: Channel.t(), installation: Installation.t()}

  @doc "Returns the channel in workspace `id`, or `:error` if it isn't added there."
  @spec new(Channel.t(), String.t()) :: {:ok, t()} | :error
  def new(%Channel{} = channel, id) do
    with {:ok, installation} <- Channel.installation(channel, id),
         do: {:ok, %__MODULE__{channel: channel, installation: installation}}
  end

  @doc "Returns the channel's own scope, used when no member asked, such as to post replies."
  @spec scope(t()) :: Wardrik.Scope.t()
  def scope(%__MODULE__{installation: installation} = workspace),
    do: acting(workspace, %Principal{id: installation.owner}, %{})

  @doc """
  Returns the channel's own scope, acting for `asked_by`, the ID of who asked for a turn, or `nil`
  when nobody did. A direct message starts a conversation that is private to its sender, so the
  channel reads the conversation for the sender to post the calls that wait in it.
  """
  @spec reading_scope(t(), String.t() | nil) :: Wardrik.Scope.t()
  def reading_scope(%__MODULE__{installation: installation} = workspace, asked_by),
    do: acting(workspace, %Principal{id: installation.owner}, %{acts_for: asked_by})

  @doc """
  Returns `member`'s scope, or what to tell them if your app doesn't know them.

  `:asked_by` is the ID of who asked for the turn the member acts on, for your authorizer to let
  them decide its calls or stop it.
  """
  @spec member_scope(t(), Member.t(), keyword()) ::
          {:ok, Wardrik.Scope.t()} | {:error, String.t()}
  def member_scope(workspace, member, opts \\ []) do
    opts = Keyword.validate!(opts, [:asked_by])
    known = if opts[:asked_by], do: %{asked_by: opts[:asked_by]}, else: %{}

    with {:ok, principal} <- identify(workspace, member),
         do: {:ok, acting(workspace, principal, known)}
  end

  @doc "Returns `member_scope/3` for the answer's member, with who asked for the turn."
  @spec deciding_scope(t(), Answer.t()) :: {:ok, Wardrik.Scope.t()} | {:error, String.t()}
  def deciding_scope(workspace, %Answer{member: member, asked_by: asked_by}),
    do: member_scope(workspace, member, asked_by: asked_by)

  @doc "Returns who `member` is in your app, or what to tell them if unknown."
  @spec identify(t(), Member.t()) :: {:ok, Principal.t()} | {:error, String.t()}
  def identify(%__MODULE__{channel: channel, installation: installation}, %Member{} = member),
    do: Channel.identify(channel, installation.workspace, member)

  @doc """
  Returns the agent the channel's `:agents` names for `:room`. Returns `:default` when the room's
  own agent answers, and `{:error, message}` to tell the member why no agent answers.

      Wardrik.Chat.Workspace.find_agent(workspace, room: "C024BE91L", direct?: false, member: member)
      #=> {:ok, "agt_01JF8X5RQ2"}

  `:member` is the member who sent the message, or who invited the bot. It's `nil` when the chat
  app doesn't say. A channel without `:agents` always returns `:default`.
  """
  @spec find_agent(t(), room: String.t(), direct?: boolean(), member: Member.t() | nil) ::
          {:ok, String.t()} | :default | {:error, String.t()}
  def find_agent(%__MODULE__{channel: %Channel{agents: nil}}, _opts), do: :default

  def find_agent(%__MODULE__{channel: channel, installation: installation} = workspace, opts) do
    {module, agents_opts} = channel.agents

    with {:ok, principal} <- identify_member(workspace, Keyword.get(opts, :member)) do
      request = %Agents.Request{
        channel: channel.name,
        workspace: installation.workspace,
        room: Keyword.fetch!(opts, :room),
        direct?: Keyword.fetch!(opts, :direct?),
        principal: principal
      }

      module.find_agent(request, agents_opts)
    end
  end

  defp identify_member(_workspace, nil), do: {:ok, nil}
  defp identify_member(workspace, member), do: identify(workspace, member)

  @doc """
  Returns the offer that a room shows for `agent`, with its ID, name and description. The name is
  its definition's `display_name`, or else the one its `Wardrik.Resolver` gives. The agent doesn't
  have to list the channel.
  """
  @spec describe_agent(t(), String.t()) :: Offer.t()
  def describe_agent(workspace, agent) do
    scope = scope(workspace)

    case Wardrik.Agent.definition(scope, agent) do
      {:ok, %Wardrik.Definition{} = definition, _missing} ->
        build_offer(scope, agent, definition)

      _unreadable ->
        %Offer{agent: agent}
    end
  end

  defp build_offer(scope, agent, definition) do
    name = definition.display_name || read_default_name(scope, agent)
    %Offer{agent: agent, name: name, description: definition.description}
  end

  defp read_default_name(scope, agent) do
    case Wardrik.Agent.resolved(scope, agent) do
      {:ok, %Wardrik.AgentResolved{defaults: defaults}} -> defaults["display_name"]
      {:error, _error} -> nil
    end
  end

  defp acting(%__MODULE__{channel: channel, installation: installation}, principal, context) do
    Wardrik.Scope.new(channel.server,
      wardrik: channel.wardrik,
      principal: principal,
      actor: {:channel, channel.name},
      context:
        Map.put(context, :installation, %{
          owner: installation.owner,
          workspace: installation.workspace
        })
    )
  end

  @doc """
  Returns the agents that list this channel and that `member` may read, sorted by ID. Without a
  member, uses the channel's own scope.
  """
  @spec list_offered_agents(t(), Member.t() | nil) :: [Offer.t()]
  def list_offered_agents(workspace, member \\ nil)

  def list_offered_agents(workspace, nil), do: offer_in(workspace, scope(workspace))

  def list_offered_agents(workspace, %Member{} = member) do
    case member_scope(workspace, member) do
      {:ok, scope} -> offer_in(workspace, scope)
      {:error, _why} -> []
    end
  end

  defp offer_in(%__MODULE__{channel: channel}, scope) do
    case Wardrik.Agents.list(scope) do
      {:ok, agents} ->
        for %{channels: channels} = agent when is_list(channels) <- agents,
            channel.name in channels,
            do: %Offer{agent: agent.id, name: agent.display_name, description: agent.description}

      {:error, _error} ->
        []
    end
  end

  @doc """
  Returns the conversation ID of `:thread` in `:room`.

      Wardrik.Chat.Workspace.conversation(workspace, room: "C024BE91L", thread: "1696.1234")
      #=> "slack.T0123.C024BE91L.1696.1234"
  """
  @spec conversation(t(), room: String.t(), thread: String.t()) :: String.t()
  def conversation(workspace, opts),
    do: prefix(workspace, Keyword.fetch!(opts, :room)) <> Keyword.fetch!(opts, :thread)

  @doc """
  Returns the thread of `:room` that `:conversation` holds. The reverse of `conversation/2`.

      Wardrik.Chat.Workspace.thread(workspace,
        room: "C024BE91L",
        conversation: "slack.T0123.C024BE91L.1696.1234"
      )
      #=> "1696.1234"
  """
  @spec thread(t(), room: String.t(), conversation: String.t()) :: String.t()
  def thread(workspace, opts) do
    held = Keyword.fetch!(opts, :conversation)
    String.replace_prefix(held, prefix(workspace, Keyword.fetch!(opts, :room)), "")
  end

  @doc """
  Returns the room and thread that `conversation` belongs to. The reverse of `conversation/2`.

      Wardrik.Chat.Workspace.locate(workspace, "slack.T0123.C024BE91L.1696.1234")
      #=> {:ok, room: "C024BE91L", thread: "1696.1234"}

  Returns `:error` when the conversation isn't a thread in one of the workspace's rooms, such as
  an agent's main conversation.
  """
  @spec locate(t(), String.t() | nil) :: {:ok, room: String.t(), thread: String.t()} | :error
  def locate(workspace, conversation) do
    with true <- thread?(workspace, conversation),
         rest = String.replace_prefix(conversation, prefix(workspace), ""),
         [room, thread] when room != "" and thread != "" <- String.split(rest, ".", parts: 2) do
      {:ok, room: room, thread: thread}
    else
      _elsewhere -> :error
    end
  end

  @doc """
  Returns whether `conversation` is a thread in one of the workspace's rooms.

      Wardrik.Chat.Workspace.thread?(workspace, "slack.T0123.C024BE91L.1696.1234")
      #=> true
  """
  @spec thread?(t(), String.t() | nil) :: boolean()
  def thread?(%__MODULE__{channel: channel, installation: installation}, conversation),
    do: thread_in?({channel.name, installation.workspace}, conversation)

  @doc """
  Returns whether `conversation` is a thread in one of the rooms of the workspace with the ID
  `workspace`, in the channel named `channel`.

      Wardrik.Chat.Workspace.thread_in?({"slack", "T0123"}, "slack.T0123.C024BE91L.1696.1234")
      #=> true
  """
  @spec thread_in?({channel :: String.t(), workspace :: String.t()}, String.t() | nil) ::
          boolean()
  def thread_in?(_place, nil), do: false

  def thread_in?({channel, workspace}, conversation),
    do: String.starts_with?(conversation, prefix_in(channel, workspace))

  defp prefix(%__MODULE__{channel: channel, installation: installation}),
    do: prefix_in(channel.name, installation.workspace)

  defp prefix_in(channel, workspace), do: Enum.join([channel, workspace, ""], ".")

  defp prefix(workspace, room), do: prefix(workspace) <> room <> "."
end
