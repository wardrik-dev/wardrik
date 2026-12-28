defmodule WardrikWeb.PageChat do
  @moduledoc """
  The chat with the dashboard's assistant that opens beside a page.

  The router's `:assistant` option finds the assistant for the person on the page. Each message
  that the person sends carries a `context`. The context describes the page, the owner, the items
  that the page lists, and the item that the person has open with its unsaved values. The
  conversation and its title show only what the person wrote, so the chat is listed by those words
  among the person's other chats. Each new chat starts a new conversation.

  The page follows the conversation with `WardrikWeb.Follow`. The function `read_call/2` reports
  where the assistant's call of the page's save tool stands, and the page's form shows it:

    * `:working` means that the assistant is answering and has not called the tool yet.
    * `{:call, call}` means that the assistant called the tool. The map `call` holds the call's
      `:id`, its `:arguments` and its `:state`. The state is `{:waiting, interrupt}` while the call
      waits for the person's approval, then `:running`, then `:ok` or `{:error, why}`.
    * `:idle` means that the form has nothing to show.
    * `:unchanged` means that the change holds no run, so the form keeps what it shows.
  """

  use Phoenix.Component

  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1, stream: 4]

  alias Phoenix.LiveView.JS
  alias WardrikWeb.Follow
  alias WardrikWeb.Timeline

  @typedoc "Where the assistant's call of the page's save tool stands. The module docs list the values."
  @type progress() :: :idle | :working | :unchanged | {:call, map()}

  @doc "Sets up the chat, closed. The page shows no chat when the person has no assistant."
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

  @doc """
  Sets up the chat on a page that has no form for the assistant to fill in, and handles the
  chat's events and the conversation's changes for the page. The function `describe` takes the
  socket and returns the context that each message carries. The page renders `toggle/1` and
  `drawer/1`.
  """
  @spec attach(Phoenix.LiveView.Socket.t(), (Phoenix.LiveView.Socket.t() -> String.t())) ::
          Phoenix.LiveView.Socket.t()
  def attach(socket, describe) do
    socket
    |> init()
    |> attach_hook(:page_chat, :handle_event, &handle_chat_event(&1, &2, &3, describe))
    |> attach_hook(:page_chat, :handle_info, &follow_chat/2)
  end

  defp handle_chat_event("chat-open", _params, socket, _describe), do: {:halt, open(socket)}
  defp handle_chat_event("chat-close", _params, socket, _describe), do: {:halt, close(socket)}
  defp handle_chat_event("chat-new", _params, socket, _describe), do: {:halt, start(socket)}

  defp handle_chat_event(event, %{"content" => content}, socket, describe)
       when event in ~w(ask chat-prompt) do
    context = describe.(socket)
    {:halt, ask(socket, content, context)}
  end

  defp handle_chat_event(event, params, socket, _describe) when event in ~w(approve deny older),
    do: {:halt, Timeline.handle_event(event, params, socket)}

  defp handle_chat_event(_event, _params, socket, _describe), do: {:cont, socket}

  defp follow_chat({Follow, _message} = message, socket) do
    reload = fn socket ->
      socket
      |> reload(nil)
      |> elem(0)
    end

    put = fn change, socket ->
      change
      |> put_change(socket, nil)
      |> elem(0)
    end

    {:halt, Follow.handle(message, socket, reload, on_event: put)}
  end

  defp follow_chat(_message, socket), do: {:cont, socket}

  @doc "Returns the start of a page's context: the page, and what the page is for."
  @spec describe_page(WardrikWeb.SettingPage.t()) :: String.t()
  def describe_page(page),
    do: "The person is writing from the dashboard's #{page.label} page. #{page.lead}"

  @doc """
  Returns `lines` under `title`, one line each, for a page's context.

      "The checks found:\n- config: ok" = WardrikWeb.PageChat.describe_list(["- config: ok"], "The checks found:")
  """
  @spec describe_list([String.t()], String.t()) :: String.t()
  def describe_list(lines, title), do: Enum.join([title | lines], "\n")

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

  @doc "Closes the chat. The page still follows the conversation."
  @spec close(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def close(socket), do: assign(socket, :chat_open, false)

  @doc "Starts a new conversation with the assistant. The chat then shows the new conversation."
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

  @doc "Sends `content` to the assistant. The `context` describes what the person sees on the page."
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
  Reads the timeline again when `WardrikWeb.Follow` asks the page to reload. Returns the socket
  and where the assistant's call of `tool` stands.
  """
  @spec reload(Phoenix.LiveView.Socket.t(), String.t() | nil) ::
          {Phoenix.LiveView.Socket.t(), progress()}
  def reload(socket, tool) do
    page = Timeline.limit_to_page(socket.assigns.input)

    case Wardrik.Scope.run(socket.assigns.scope, "agent.timeline", page) do
      {:ok, timeline} -> show_timeline(socket, timeline, tool)
      {:error, _error} -> {socket, nil}
    end
  end

  @doc """
  Shows a change that `WardrikWeb.Follow` passes to the page. Returns the socket and where the
  assistant's call of `tool` stands.
  """
  @spec put_change(map(), Phoenix.LiveView.Socket.t(), String.t() | nil) ::
          {Phoenix.LiveView.Socket.t(), progress()}
  def put_change(change, socket, tool) do
    change
    |> Timeline.put_change(socket)
    |> put_items(change, tool)
  end

  defp show_timeline(socket, timeline, tool) do
    socket
    |> Timeline.put_timeline(timeline)
    |> put_items(timeline, tool)
  end

  defp put_items(socket, %{"items" => items}, tool) do
    read = read_call(items, tool)
    {assign(socket, :chat_working, read == :working), read}
  end

  defp put_items(socket, _change, _tool), do: {socket, :unchanged}

  @doc "Returns where the assistant's call of `tool` stands in the newest run in `items`."
  @spec read_call([map()], String.t() | nil) :: progress()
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
      {nil, _status} -> :idle
      {step, _status} -> {:call, read_step(step, run)}
    end
  end

  defp read_step(step, run) do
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
  Shows on the page where the assistant's call stands, in the shape that `reload/2` and
  `put_change/3` return.

  The socket's `call` assign holds the call, `:working` while the assistant works without one, or
  `nil`. For a new call, or a call whose state changed, `take` returns the socket with the call's
  arguments in the page's form and `call` assigned.
  """
  @spec show_call(
          {Phoenix.LiveView.Socket.t(), progress()},
          (Phoenix.LiveView.Socket.t(), map() -> Phoenix.LiveView.Socket.t())
        ) :: Phoenix.LiveView.Socket.t()
  def show_call({socket, :unchanged}, _take), do: socket
  def show_call({socket, :idle}, _take), do: assign(socket, :call, nil)
  def show_call({socket, :working}, _take), do: assign(socket, :call, :working)

  def show_call(
        {%{assigns: %{call: %{id: id, state: state}}} = socket, {:call, %{id: id, state: state}}},
        _take
      ),
      do: socket

  def show_call({socket, {:call, call}}, take), do: take.(socket, call)

  @doc "Names where a call stands, for the form's `data-call`."
  @spec name_call(map() | :working | nil) :: String.t() | nil
  def name_call(nil), do: nil
  def name_call(:working), do: "working"
  def name_call(%{state: {:waiting, _interrupt}}), do: "waiting"
  def name_call(%{state: :running}), do: "saving"
  def name_call(%{state: :ok}), do: "saved"
  def name_call(%{state: {:error, _why}}), do: "error"

  @doc "Says where a call stands, above the form. `noun` names what the form saves."
  @spec describe_call(map() | :working, String.t()) :: String.t()
  def describe_call(:working, _noun), do: "The assistant is working on your request…"

  def describe_call(%{state: {:waiting, _interrupt}}, noun),
    do: "The assistant filled in this form. Press Save to let the assistant save the #{noun}."

  def describe_call(%{state: :running}, noun), do: "The assistant is saving the #{noun}…"
  def describe_call(%{state: :ok}, noun), do: "The assistant saved the #{noun}."

  def describe_call(%{state: {:error, why}}, noun),
    do: "The assistant couldn't save the #{noun}. #{why}"

  @doc """
  Lists the links of the chat's Details menu, each as a label and a path: the conversation on the chat
  page, then the assistant's tabs that the chat page shows. The `input` names the
  assistant and the conversation. It's `nil`, and the list is empty, until the chat first opens.
  """
  @spec list_links(WardrikWeb.Dashboard.t(), map() | nil) :: [{String.t(), String.t()}]
  def list_links(_dashboard, nil), do: []

  def list_links(dashboard, %{"agent" => agent, "conversation" => conversation}) do
    chat = WardrikWeb.path(dashboard, ["chat", agent], %{"conversation" => conversation})
    [{"Full page", chat} | WardrikWeb.AgentLive.links(dashboard, agent, conversation)]
  end

  @doc """
  The round button at the lower right of the window that opens the chat. The button shows only when the
  person has an assistant, and it hides while the chat is open.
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
      title="Ask the assistant"
    >
      <svg viewBox="0 0 24 24" width="24" height="24" aria-hidden="true">
        <path
          d="M21 12a8 8 0 0 1-8 8H4l2-3.2A8 8 0 1 1 21 12Z"
          fill="none"
          stroke="currentColor"
          stroke-width="1.9"
          stroke-linejoin="round"
        />
      </svg>
      <span class="page-chat-label">Ask the assistant</span>
    </button>
    """
  end

  @doc """
  Shows the chat in a panel that slides in from the right edge of the window. Before anyone writes
  in the conversation, the chat shows `hint` and offers `prompts` that the person can click to send.
  A page whose assistant only answers questions gives a `hint` that says so.
  """
  attr :chat, :boolean, required: true
  attr :open, :boolean, required: true
  attr :items, :any, required: true, doc: "The page's `@streams.items`."
  attr :more, :boolean, required: true
  attr :shown, :list, required: true
  attr :working, :boolean, required: true
  attr :prompts, :list, required: true
  attr :links, :list, required: true, doc: "The Details menu's links, from `list_links/2`."

  attr :timezone, :string,
    default: "Etc/UTC",
    doc: "The deployment's time zone: the page's `@timezone`."

  attr :hint, :string,
    default: "The assistant sees this page. Ask it to add or change something here."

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
      <div class="page-chat-body" data-follow>
        <div class="page-chat-flow">
          <div :if={@shown == [] and !@working} id="page-chat-prompts" class="prompts">
            <p class="sub">{@hint}</p>
            <button
              :for={prompt <- @prompts}
              type="button"
              class="prompt"
              phx-click={JS.push("chat-prompt", value: %{content: prompt})}
            >
              {prompt}
            </button>
          </div>
          <Timeline.timeline items={@items} more={@more} chat={true} timezone={@timezone} empty="" />
          <.live_component module={WardrikWeb.Drafts} id="drafts" chat={true} />
          <div :if={@working} id="page-chat-working" class="working" role="status">
            <span class="dot-pulse" aria-hidden="true"></span> Working…
          </div>
        </div>
      </div>
      <Timeline.composer placeholder="Ask the assistant">
        <:link :for={{label, path} <- @links} navigate={path}>{label}</:link>
      </Timeline.composer>
    </aside>
    """
  end
end
