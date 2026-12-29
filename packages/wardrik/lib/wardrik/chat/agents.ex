defmodule Wardrik.Chat.Agents do
  @moduledoc """
  Chooses the agent that answers in a room, or in a member's direct messages. Give the module as a
  channel's `:agents` option.

  A channel is one chat app that Wardrik is connected to: see [Chat apps](chat.md). Without this
  option, someone in the room picks its agent, and `Wardrik.Chat.Rooms` keeps the choice.

      slack: {WardrikSlack, ..., agents: {MyApp.ChatAgents, []}}

      defmodule MyApp.ChatAgents do
        @behaviour Wardrik.Chat.Agents

        @impl true
        def find_agent(%Wardrik.Chat.Agents.Request{direct?: true, principal: principal}, _opts) do
          case MyApp.Assistants.for(principal.id) do
            %MyApp.Assistant{agent_id: id} -> {:ok, id}
            nil -> {:error, "You have no assistant yet."}
          end
        end

        def find_agent(%Wardrik.Chat.Agents.Request{room: room}, _opts) do
          case MyApp.Projects.for_room(room) do
            %MyApp.Project{agent_id: id} -> {:ok, id}
            nil -> :default
          end
        end
      end

  `c:find_agent/2` returns one of these:

    * `{:ok, agent}` - the agent answers in the room. It doesn't have to list the channel in its
      definition, so it isn't offered when someone picks a room's agent. Your authorizer still
      decides each message the member sends it.
    * `:default` - the agent the room was bound to when the bot joined answers. In a direct
      message, no agent answers.
    * `{:error, message}` - the member is told `message`, and no agent answers.

  Wardrik calls `c:find_agent/2` when the bot joins a room, and again for each message the bot
  answers. It isn't called for a reply in a thread, because the agent that answers the thread
  answers the reply. Without `:agents`, each room uses the agent it was bound to, and no agent
  answers direct messages.
  """

  alias Wardrik.Chat.Agents.Request

  @doc "Returns the ID of the agent that answers the request, `:default`, or what to tell the member."
  @callback find_agent(Request.t(), opts :: term()) ::
              {:ok, String.t()} | :default | {:error, String.t()}
end
