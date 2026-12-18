defmodule WardrikWeb.Timeline do
  @moduledoc """
  An agent's conversation as people read it: the messages, each run's text and tool calls, the
  calls that wait on a person, and the answer as it streams in. The agent page and the chat page
  both show it.

  A page that shows it assigns `:scope` and `:input` (the agent and conversation). It calls
  `init/1` when it mounts, and `put_items/2` each time it reads `agent.timeline`:

      def mount(_params, _session, socket), do: {:ok, socket |> WardrikWeb.Timeline.init() |> load()}

      <WardrikWeb.Timeline.timeline items={@streams.items} />
      <.live_component module={WardrikWeb.Drafts} id="drafts" />

  The items are a LiveView stream: the server doesn't keep them, and the browser updates only the
  items that changed. `WardrikWeb.Drafts` shows the answer being written. The page passes its events here:

      def handle_event(event, params, socket) when event in ~w(ask approve deny),
        do: {:noreply, WardrikWeb.Timeline.handle_event(event, params, socket, &load/1)}

      def handle_info({WardrikWeb.Follow, _message} = message, socket),
        do: {:noreply, WardrikWeb.Follow.handle(message, socket, &load/1, on_event: &WardrikWeb.Timeline.add_draft/2)}
  """

  use Phoenix.Component

  import Phoenix.LiveView,
    only: [
      clear_flash: 1,
      push_event: 3,
      send_update: 2,
      put_flash: 3,
      stream: 3,
      stream: 4,
      stream_configure: 3,
      attach_hook: 4
    ]

  import WardrikWeb.Components

  alias Phoenix.LiveView.JS

  @draw_every 100

  @markdown [
    extension: [strikethrough: true, table: true, autolink: true, tasklist: true],
    render: [hardbreaks: true],
    sanitize: MDEx.Document.default_sanitize_options()
  ]

  @doc "Prepares the socket to show a conversation, with no items and no drafts yet."
  @spec init(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def init(socket) do
    socket
    |> stream_configure(:items, dom_id: &"item-#{&1["id"]}")
    |> stream(:items, [])
    |> assign(shown: [], received: %{}, finished: [], draw_due: false)
    |> attach_hook(:draw_drafts, :handle_info, &draw_drafts/2)
  end

  @doc """
  Forgets which items the browser has, so the next `put_items/2` sends all of them.

  Call it before the page shows the timeline again after hiding it.
  """
  @spec forget_shown(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def forget_shown(socket), do: assign(socket, :shown, [])

  @doc """
  Shows `items`, as `agent.timeline` returns them. Sends the browser the items that are new or
  changed since the last call.

  When an item it showed before is gone, as after the conversation is cleared, it replaces them all.
  The answers that finished streaming go in the same update, since the items now hold them.
  """
  @spec put_items(Phoenix.LiveView.Socket.t(), [map()]) :: Phoenix.LiveView.Socket.t()
  def put_items(socket, items) do
    shown = Enum.map(items, &{&1["id"], :erlang.phash2(&1)})
    before = socket.assigns.shown

    socket =
      socket
      |> assign(:shown, shown)
      |> drop_finished()

    if continues?(shown, before),
      do: stream(socket, :items, list_changed(items, shown, before)),
      else: stream(socket, :items, items, reset: true)
  end

  defp drop_finished(%{assigns: %{finished: []}} = socket), do: socket

  defp drop_finished(socket) do
    socket
    |> update(:received, &Map.drop(&1, socket.assigns.finished))
    |> assign(:finished, [])
    |> draw()
  end

  defp continues?(shown, before) do
    before_ids = Enum.map(before, &elem(&1, 0))

    shown
    |> Enum.map(&elem(&1, 0))
    |> List.starts_with?(before_ids)
  end

  defp list_changed(items, shown, before) do
    before = MapSet.new(before)

    items
    |> Enum.zip(shown)
    |> Enum.reject(fn {_item, version} -> version in before end)
    |> Enum.map(&elem(&1, 0))
  end

  @doc """
  Runs the page's `"ask"`, `"approve"` or `"deny"` event on the agent, then calls `reload` with
  the socket. An error goes to the flash.
  """
  @spec handle_event(String.t(), map(), Phoenix.LiveView.Socket.t(), (term() -> term())) ::
          Phoenix.LiveView.Socket.t()
  def handle_event("ask", %{"content" => content}, socket, reload) do
    case String.trim(content) do
      "" ->
        socket

      content ->
        act(socket, "agent.ask", %{"content" => content}, nil, &clear_composer(&1, reload))
    end
  end

  def handle_event("approve", %{"interrupt" => id} = params, socket, reload) do
    input = put_present(%{"interrupt" => id}, "note", params["note"])
    act(socket, "agent.approve", input, "Approved.", reload)
  end

  def handle_event("deny", %{"interrupt" => id} = params, socket, reload) do
    input = put_present(%{"interrupt" => id}, "reason", params["reason"])
    act(socket, "agent.deny", input, "Rejected.", reload)
  end

  # A message that fails to send stays in the composer.
  defp clear_composer(socket, reload) do
    socket
    |> push_event("composer:sent", %{})
    |> reload.()
  end

  @doc """
  Runs operation `id` on the page's agent with `input`. Says `done` in the flash, unless it's
  `nil`, and calls `reload` with the socket. An error goes to the flash.
  """
  @spec act(Phoenix.LiveView.Socket.t(), String.t(), map(), String.t() | nil, (term() -> term())) ::
          Phoenix.LiveView.Socket.t()
  def act(socket, id, input, done, reload) do
    case Wardrik.Scope.run(socket.assigns.scope, id, Map.merge(socket.assigns.input, input)) do
      {:ok, _answer} ->
        socket
        |> clear_flash()
        |> then(&if(done, do: put_flash(&1, :info, done), else: &1))
        |> reload.()

      {:error, error} ->
        put_flash(socket, :error, error.message)
    end
  end

  defp put_present(map, _key, value) when value in [nil, ""], do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)

  @doc """
  Adds a streamed piece of an answer. A complete answer stays until `put_items/2` shows the items
  that hold it, so it never leaves the page in between.

  `WardrikWeb.Drafts` shows the pieces at most once every #{@draw_every} ms.
  """
  @spec add_draft(map(), Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def add_draft(
        %{
          "type" => "wardrik.message.delta",
          "data" => %{"message" => %{"id" => id}, "delta" => delta}
        },
        socket
      ) do
    socket
    |> update(:received, &Map.update(&1, id, delta, fn text -> text <> delta end))
    |> schedule_draw()
  end

  def add_draft(
        %{"type" => "wardrik.message.completed", "data" => %{"message" => %{"id" => id}}},
        socket
      ) do
    update(socket, :finished, &[id | &1])
  end

  def add_draft(_event, socket), do: socket

  defp schedule_draw(%{assigns: %{draw_due: true}} = socket), do: socket

  defp schedule_draw(socket) do
    Process.send_after(self(), {__MODULE__, :draw}, @draw_every)
    assign(socket, :draw_due, true)
  end

  defp draw_drafts({__MODULE__, :draw}, socket) do
    socket = assign(socket, :draw_due, false)
    {:halt, draw(socket)}
  end

  defp draw_drafts(_message, socket), do: {:cont, socket}

  defp draw(socket) do
    send_update(WardrikWeb.Drafts, id: "drafts", drafts: socket.assigns.received)
    socket
  end

  @doc """
  The conversation's messages and runs, oldest first.

  `chat` shows it as a chat: no run headers, costs or models, and thinking folded away.
  """
  attr :items, :any, required: true, doc: "The page's `@streams.items`."
  attr :chat, :boolean, default: false
  attr :empty, :string, default: "No messages yet."

  @spec timeline(map()) :: Phoenix.LiveView.Rendered.t()
  def timeline(assigns) do
    ~H"""
    <div class={["timeline", @chat && "chat"]} id="timeline" phx-hook="FollowEnd" phx-update="stream">
      <div class="card empty" id="timeline-empty">{@empty}</div>
      <.item :for={{id, item} <- @items} id={id} item={item} chat={@chat} />
    </div>
    """
  end

  attr :id, :string, required: true
  attr :item, :map, required: true
  attr :chat, :boolean, required: true

  defp item(%{item: %{"kind" => "user"}} = assigns) do
    ~H"""
    <article id={@id} class="msg user">
      <header :if={!@chat}>
        <b>{@item["sender"] || "user"}</b><span>{ago(@item["at"])}</span>
      </header>
      <div class="text">{@item["text"]}</div>
    </article>
    """
  end

  defp item(%{item: %{"kind" => "run"}} = assigns) do
    ~H"""
    <article id={@id} class="msg">
      <header :if={!@chat}>
        <span><b>Run</b> <span :if={@item["model"]} class="mono">{@item["model"]}</span></span>
        <span class="actions">
          <span>{micro_usd(@item["cost_micro_usd"])}</span>
          <span>{ago(@item["started_at"])}</span>
          <.status value={@item["status"]} />
        </span>
      </header>
      <.step
        :for={{step, index} <- Enum.with_index(@item["steps"] || [])}
        :key={index}
        id={"#{@id}-step-#{index}"}
        step={step}
        chat={@chat}
      />
      <div :if={@item["error"]} class="step">
        <span class="pill error">error</span> {@item["error"]}
      </div>
      <.ask
        :for={interrupt <- @item["interrupts"] || []}
        :if={@item["status"] == "waiting"}
        interrupt={interrupt}
      />
    </article>
    """
  end

  @doc """
  The name a person reads for tool `name`: an MCP tool's `server__tool` as `server/tool`, as
  policies name it.
  """
  @spec tool_name(String.t() | nil) :: String.t()
  def tool_name(nil), do: "a tool"
  def tool_name(name), do: String.replace(name, "__", "/", global: false)

  @doc "The box to write a message in. Enter sends it; Shift+Enter starts a new line. It empties once the message is sent."
  attr :placeholder, :string, default: "Send a message"

  @spec composer(map()) :: Phoenix.LiveView.Rendered.t()
  def composer(assigns) do
    ~H"""
    <form class="composer" phx-submit="ask">
      <textarea
        name="content"
        placeholder={@placeholder}
        aria-label="Message"
        phx-hook="SendOnEnter"
        phx-mounted={JS.ignore_attributes(["style"])}
        id="composer"
      ></textarea>
      <button class="btn primary">Send</button>
    </form>
    """
  end

  @doc "Markdown, as HTML. Raw HTML and unsafe links in it are dropped."
  attr :text, :string, required: true

  @spec markdown(map()) :: Phoenix.LiveView.Rendered.t()
  def markdown(assigns) do
    assigns = assign(assigns, :html, MDEx.to_html!(assigns.text, @markdown))

    ~H"""
    <div class="text md">{Phoenix.HTML.raw(@html)}</div>
    """
  end

  attr :id, :string, required: true
  attr :step, :map, required: true
  attr :chat, :boolean, required: true

  defp step(%{step: %{"type" => "text"}} = assigns) do
    ~H"""
    <div class="step"><.markdown text={@step["text"]} /></div>
    """
  end

  defp step(%{step: %{"type" => "thinking"}, chat: true} = assigns) do
    ~H"""
    <details class="step thinking" id={@id} phx-mounted={JS.ignore_attributes(["open"])}>
      <summary>Thinking</summary>
      <div class="text">{@step["text"]}</div>
    </details>
    """
  end

  defp step(%{step: %{"type" => "thinking"}} = assigns) do
    ~H"""
    <div class="step thinking">
      <div class="text">{@step["text"]}</div>
    </div>
    """
  end

  defp step(%{step: %{"type" => "tool"}} = assigns) do
    ~H"""
    <div class="step">
      <div class="tool">
        <span class="sub">tool</span><code>{@step["name"]}</code><.status value={@step["status"]} />
      </div>
      <div :if={@step["error"]} class="sub">{@step["error"]}</div>
      <details id={"#{@id}-calls"} phx-mounted={JS.ignore_attributes(["open"])}>
        <summary>Arguments and result</summary>
        <.json value={%{"arguments" => @step["arguments"], "result" => @step["result"]}} />
      </details>
    </div>
    """
  end

  defp step(assigns) do
    ~H"""
    <div class="step">
      <div class="tool">
        <span class="sub">delegate</span><code>{@step["name"] || "task"}</code><.status value={
          @step["status"]
        } /><span class="sub">{@step["tools"]} tool calls</span>
      </div>
      <div :if={@step["answer"]} class="text">{@step["answer"]}</div>
    </div>
    """
  end

  # Arguments a person can read at a glance: a few short values, none of them nested.
  defp plain?(arguments) when is_map(arguments) and map_size(arguments) in 1..6,
    do: Enum.all?(arguments, fn {_key, value} -> short?(value) end)

  defp plain?(_arguments), do: false

  defp short?(value) when is_binary(value), do: String.length(value) <= 300
  defp short?(value), do: is_number(value) or is_boolean(value)

  attr :interrupt, :map, required: true

  defp ask(assigns) do
    ~H"""
    <div class="ask">
      <div class="why">
        {@interrupt["message"] || "Allow #{tool_name(@interrupt["name"])}?"}
      </div>
      <div class="sub">
        Waiting for your approval to use <code>{tool_name(@interrupt["name"])}</code>.
        <span :for={label <- @interrupt["labels"] || []} class="tag">{label}</span>
      </div>
      <dl :if={plain?(@interrupt["arguments"])} class="args">
        <%= for {key, value} <- @interrupt["arguments"] do %>
          <dt>{key}</dt>
          <dd><code>{value}</code></dd>
        <% end %>
      </dl>
      <details
        :if={@interrupt["arguments"] && !plain?(@interrupt["arguments"])}
        phx-mounted={JS.ignore_attributes(["open"])}
      >
        <summary>Arguments</summary>
        <.json value={@interrupt["arguments"]} />
      </details>
      <form phx-submit="approve">
        <input type="hidden" name="interrupt" value={@interrupt["id"]} />
        <input type="text" name="note" placeholder="Note (optional)" aria-label="Note" />
        <button class="btn primary">Approve</button>
        <button
          class="btn danger"
          type="button"
          phx-click="deny"
          phx-value-interrupt={@interrupt["id"]}
        >Reject</button>
      </form>
    </div>
    """
  end
end
