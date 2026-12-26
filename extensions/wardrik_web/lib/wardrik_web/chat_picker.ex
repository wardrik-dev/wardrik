defmodule WardrikWeb.ChatPicker do
  @moduledoc false
  use Phoenix.Component

  alias WardrikWeb.Dashboard

  @doc """
  The buttons at the top of the chat page that name the open agent and the open chat, and the menus
  that switch them.

  The chat menu lists the person's latest chats across agents, and searches them with the page's
  `search` event. Both menus count the calls that are waiting for a person. The chat button counts
  those in the other chats, because the open chat shows its own.
  """
  attr :dashboard, Dashboard, required: true

  attr :agents, :list,
    required: true,
    doc: "the agents to chat with, each with an `id` and a `name`"

  attr :agent, :string, required: true, doc: "the open agent's ID"
  attr :name, :string, required: true, doc: "the open agent's name"
  attr :names, :map, required: true, doc: "each agent's name, by its ID"
  attr :recent, :list, required: true, doc: "the chats, the one with the latest message first"
  attr :search, :string, required: true, doc: "the text that the chats are searched for"
  attr :conversation, :string, required: true, doc: "the open chat's ID"
  attr :title, :string, required: true, doc: "the open chat's title"
  attr :waiting, :list, required: true, doc: "the calls that are waiting for a person"

  @spec picker(map()) :: Phoenix.LiveView.Rendered.t()
  def picker(assigns) do
    ~H"""
    <div class="picker">
      <h1>
        <button
          type="button"
          class="pick-agent"
          popovertarget="agent-menu"
          title={"#{@name}. Switch agent"}
        >
          <span class="name">{@name}</span><.arrow />
        </button>
      </h1>
      <button
        type="button"
        class="pick-chat"
        popovertarget="chat-menu"
        title={"#{@title}. Switch chat"}
      >
        <span class="name">{@title}</span>
        <.waiting count={count_elsewhere(@waiting, @agent, @conversation)} /><.arrow />
      </button>
      <button
        type="button"
        class="pick-new"
        phx-click="new"
        phx-value-agent={@agent}
        aria-label={"New chat with #{@name}"}
        title={"New chat with #{@name}"}
      >
        <svg viewBox="0 0 24 24" width="18" height="18" aria-hidden="true">
          <path d="M12 5v14M5 12h14" />
        </svg>
      </button>
      <nav id="agent-menu" class="pick-menu" popover aria-label="Agents">
        <.link
          :for={agent <- @agents}
          :key={agent.id}
          navigate={WardrikWeb.path(@dashboard, ["chat", agent.id])}
          aria-current={agent.id == @agent && "true"}
          title={agent.id}
        >
          <span class="name">{agent.name}</span>
          <.waiting count={count_agent(@waiting, agent.id)} />
        </.link>
      </nav>
      <nav id="chat-menu" class="pick-menu" popover aria-label="Chats">
        <form id="chat-search" phx-change="search" phx-submit="search">
          <input
            type="search"
            name="search"
            value={@search}
            placeholder="Find a chat"
            aria-label="Find a chat"
            autocomplete="off"
            phx-debounce="200"
          />
        </form>
        <p :if={@recent == []} class="none">
          {if @search == "", do: "No chats yet.", else: "No chat matches."}
        </p>
        <.link
          :for={%{"agent" => agent, "id" => id, "title" => title} <- @recent}
          :key={{agent, id}}
          class="thread"
          navigate={WardrikWeb.path(@dashboard, ["chat", agent], %{"conversation" => id})}
          aria-current={agent == @agent && id == @conversation && "page"}
        >
          <span class="name">{title}<small>{Map.get(@names, agent, agent)}</small></span>
          <.waiting count={count_chat(@waiting, agent, id)} />
        </.link>
      </nav>
    </div>
    """
  end

  defp arrow(assigns) do
    ~H"""
    <svg viewBox="0 0 24 24" width="14" height="14" aria-hidden="true"><path d="m6 9 6 6 6-6" /></svg>
    """
  end

  attr :count, :integer, required: true

  defp waiting(assigns) do
    ~H"""
    <span :if={@count > 0} class="count" title="Waiting for your approval">{@count}</span>
    """
  end

  defp count_agent(waiting, agent), do: Enum.count(waiting, &(&1["agent"]["id"] == agent))

  defp count_chat(waiting, agent, id), do: Enum.count(waiting, &in_chat?(&1, agent, id))

  defp count_elsewhere(waiting, agent, id),
    do: length(waiting) - count_chat(waiting, agent, id)

  defp in_chat?(call, agent, id),
    do: call["agent"]["id"] == agent and call["conversation"] == id
end
