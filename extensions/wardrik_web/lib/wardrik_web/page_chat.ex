defmodule WardrikWeb.PageChat do
  @moduledoc """
  The chat with the dashboard's assistant that opens beside a settings page.

  The router's `:assistant` finds the assistant for the person on the page. Each message carries, as its
  `context`, what the person sees: the page, the owner, the items, and the item they have open with
  its unsaved values. The conversation shows only what the person wrote, so it is listed by that
  among their other chats. A new chat starts a new conversation.

  The page follows the conversation with `WardrikWeb.Follow`, and `read_call/2` tells it where the
  assistant's call of the page's save tool stands, so the page's form can show it:

    * `:working` - the assistant is working on an answer and has not called the tool yet.
    * `{:call, call}` - the assistant called the tool. `call` has the call's `:id`, its
      `:arguments`, and its `:state`: `{:waiting, interrupt}` while it waits for the person,
      `:running`, `:ok`, or `{:error, why}`.
    * `nil` - nothing for the form to show.
  """

  use Phoenix.Component

  import Phoenix.LiveView, only: [connected?: 1, stream: 4]

  alias Phoenix.LiveView.JS
  alias WardrikWeb.Follow
  alias WardrikWeb.Timeline

  @doc "Readies the chat, closed. A page with no assistant for the person has none."
  @spec init(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def init(socket) do
    assistant = find_assistant(socket.assigns.dashboard.assistant, socket.assigns.scope)

    socket
    |> Timeline.init()
    |> assign(
      assistant: assistant,
      chat: assistant != nil,
      chat_open: false,
      chat_working: false,
      input: nil
    )
  end

  defp find_assistant(nil, _scope), do: nil
  defp find_assistant({module, function}, scope), do: apply(module, function, [scope])

  @doc "Opens the chat. The first time, it starts a new conversation."
  @spec open(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def open(%{assigns: %{input: nil}} = socket) do
    socket
    |> start()
    |> assign(:chat_open, true)
  end

  def open(socket), do: assign(socket, :chat_open, true)

  @doc "Closes the chat. The page keeps following the conversation."
  @spec close(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def close(socket), do: assign(socket, :chat_open, false)

  @doc "Starts a new conversation with the assistant, in place of the one the chat shows."
  @spec start(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def start(socket) do
    input = %{
      "agent" => socket.assigns.assistant,
      "conversation" => Wardrik.Conversation.new_id()
    }

    socket
    |> assign(input: input, chat_working: false, shown: [], more: false)
    |> stream(:items, [], reset: true)
    |> follow(input)
  end

  defp follow(socket, input) do
    if connected?(socket),
      do: Follow.start(socket, "agent.timeline", Timeline.limit_to_page(input)),
      else: socket
  end

  @doc "Sends `content` to the assistant, with `context`: what the person sees on the page."
  @spec ask(Phoenix.LiveView.Socket.t(), String.t(), String.t()) :: Phoenix.LiveView.Socket.t()
  def ask(%{assigns: %{input: nil}} = socket, content, context) do
    socket
    |> start()
    |> ask(content, context)
  end

  def ask(socket, content, context) do
    socket
    |> assign(:chat_working, String.trim(content) != "")
    |> Timeline.ask(content, %{"context" => context})
  end

  @doc """
  Reads the timeline again after `WardrikWeb.Follow` asks the page to, and returns where the
  assistant's call of `tool` stands. See the module docs.
  """
  @spec reload(Phoenix.LiveView.Socket.t(), String.t() | nil) ::
          {Phoenix.LiveView.Socket.t(), term()}
  def reload(socket, tool) do
    page = Timeline.limit_to_page(socket.assigns.input)

    case Wardrik.Scope.run(socket.assigns.scope, "agent.timeline", page) do
      {:ok, timeline} -> put_items(Timeline.put_timeline(socket, timeline), timeline, tool)
      {:error, _error} -> {socket, nil}
    end
  end

  @doc """
  Shows a change that `WardrikWeb.Follow` hands on, and returns where the assistant's call of
  `tool` stands, as `reload/2` does.
  """
  @spec put_change(map(), Phoenix.LiveView.Socket.t(), String.t() | nil) ::
          {Phoenix.LiveView.Socket.t(), term()}
  def put_change(change, socket, tool),
    do: put_items(Timeline.put_change(change, socket), change, tool)

  defp put_items(socket, %{"items" => items}, tool) do
    read = read_call(items, tool)
    {assign(socket, :chat_working, read == :working), read}
  end

  defp put_items(socket, _change, _tool), do: {socket, :unchanged}

  @doc "Returns where the newest run in `items` stands with its call of `tool`. See the module docs."
  @spec read_call([map()], String.t() | nil) :: term()
  def read_call(items, tool) do
    items
    |> Enum.filter(&(&1["kind"] == "run"))
    |> List.last()
    |> read_run(tool)
  end

  defp read_run(nil, _tool), do: :unchanged

  defp read_run(run, tool) do
    steps = Enum.filter(run["steps"] || [], &(&1["type"] == "tool" and &1["name"] == tool))

    case {List.last(steps), run["status"]} do
      {nil, "running"} -> :working
      {nil, _status} -> nil
      {step, _status} -> {:call, describe_call(step, run)}
    end
  end

  defp describe_call(step, run) do
    id = String.replace_prefix(step["id"], "tool-", "")

    %{
      id: id,
      arguments: step["arguments"] || %{},
      state: read_state(step, find_interrupt(run, id))
    }
  end

  defp find_interrupt(run, id),
    do: Enum.find(run["interrupts"] || [], &(&1["tool_call_id"] == id))

  defp read_state(%{"status" => "running"}, %{"id" => interrupt}), do: {:waiting, interrupt}
  defp read_state(%{"status" => "running"}, nil), do: :running
  defp read_state(%{"status" => "ok"}, _interrupt), do: :ok

  defp read_state(%{"status" => status} = step, _interrupt) when status in ["error", "denied"],
    do: {:error, step["error"] || "The assistant's call was refused."}

  defp read_state(_step, _interrupt), do: :running

  @doc """
  The button at the lower right of the window that opens the chat. It shows only where the
  dashboard names an assistant, while the chat is closed.
  """
  attr :chat, :boolean, required: true
  attr :open, :boolean, required: true

  @spec toggle(map()) :: Phoenix.LiveView.Rendered.t()
  def toggle(assigns) do
    ~H"""
    <button
      :if={@chat}
      id="page-chat-open"
      class="page-chat-fab"
      type="button"
      phx-click="chat-open"
      data-open={to_string(@open)}
      aria-controls="page-chat"
      aria-expanded={to_string(@open)}
    >
      Ask the assistant
    </button>
    """
  end

  @doc """
  The chat, as a panel that slides in from the right edge of the window. `prompts` are what it offers to send before
  anyone has written in the conversation.
  """
  attr :chat, :boolean, required: true
  attr :open, :boolean, required: true
  attr :items, :any, required: true, doc: "The page's `@streams.items`."
  attr :more, :boolean, required: true
  attr :shown, :list, required: true
  attr :working, :boolean, required: true
  attr :prompts, :list, required: true

  @spec drawer(map()) :: Phoenix.LiveView.Rendered.t()
  def drawer(assigns) do
    ~H"""
    <aside
      :if={@chat}
      id="page-chat"
      class="page-chat"
      data-open={to_string(@open)}
      aria-label="Chat with the assistant"
      inert={!@open}
    >
      <header>
        <b>Assistant</b>
        <button type="button" class="btn small" phx-click="chat-new">New chat</button>
        <button type="button" class="btn small" phx-click="chat-close" aria-label="Close the chat">
          Close
        </button>
      </header>
      <div class="page-chat-body">
        <div :if={@shown == [] and !@working} id="page-chat-prompts" class="prompts">
          <p class="sub">The assistant sees this page. Ask it to add or change something here.</p>
          <button
            :for={prompt <- @prompts}
            type="button"
            class="prompt"
            phx-click={JS.push("chat-prompt", value: %{content: prompt})}
          >
            {prompt}
          </button>
        </div>
        <Timeline.timeline items={@items} more={@more} chat={true} empty="" />
        <.live_component module={WardrikWeb.Drafts} id="drafts" chat={true} />
        <div :if={@working} id="page-chat-working" class="working" role="status">
          <span class="dot-pulse" aria-hidden="true"></span> Working…
        </div>
      </div>
      <Timeline.composer placeholder="Ask the assistant" />
    </aside>
    """
  end
end
