defmodule WardrikWeb.Timeline do
  @moduledoc """
  An agent's conversation as people read it: the messages, each run's text and tool calls, the
  calls that wait on a person, and the answer as it streams in. The agent page and the chat page
  both show it.

  A page that shows it assigns `:scope` and `:input` (the agent and conversation). It calls
  `init/1` when it mounts. Each time the page loads, it calls `agent.timeline` with the input that
  `limit_to_page/1` returns, and passes the answer to `put_timeline/2`:

      def mount(_params, _session, socket), do: {:ok, socket |> WardrikWeb.Timeline.init() |> load()}

      <WardrikWeb.Timeline.timeline items={@streams.items} more={@more} timezone={@timezone} />
      <.live_component module={WardrikWeb.Drafts} id="drafts" />

  The items are a LiveView stream: the server doesn't keep them, and the browser updates only the
  items that changed. The page shows the newest 30 items. When the reader scrolls to the top, the
  page adds the 30 items before them. `WardrikWeb.Drafts` shows the answer being written.

  The page follows its agent with `WardrikWeb.Follow`, and passes its events here:

      def handle_event(event, params, socket) when event in ~w(ask approve deny older),
        do: {:noreply, WardrikWeb.Timeline.handle_event(event, params, socket)}

      def handle_info({WardrikWeb.Follow, _message} = message, socket),
        do: {:noreply, WardrikWeb.Follow.handle(message, socket, &load/1, on_event: &WardrikWeb.Timeline.add_draft/2)}

  When the person sends a message, the message shows at once, with the ID that the agent stores it
  under, so the agent's copy replaces it where it is. When they approve or reject a call,
  the approval card says at once that the decision is being sent. The page sends the message or
  the decision to the agent in the background, and keeps updating in the meantime. Once the agent
  has it, the page loads the conversation again through `WardrikWeb.Follow`. If the agent doesn't
  get it, the flash says why, the message goes back into the composer, and the approval card shows
  its buttons again.
  """

  use Phoenix.Component

  import Phoenix.LiveView,
    only: [
      clear_flash: 1,
      push_event: 3,
      send_update: 2,
      put_flash: 3,
      start_async: 3,
      stream: 3,
      stream: 4,
      stream_configure: 3,
      stream_delete: 3,
      stream_insert: 3,
      attach_hook: 4
    ]

  import WardrikWeb.Components

  alias Phoenix.LiveView.JS
  alias WardrikWeb.SecretForm
  alias WardrikWeb.Timeline.Chunk
  alias WardrikWeb.Timeline.Surfaces

  @basic WardrikA2UI.Catalog.basic().id
  @draw_every 100
  @page 30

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
    |> assign(shown: [], more: false, received: %{}, finished: [], draw_due: false)
    |> assign(:surfaces, Surfaces.new())
    |> attach_hook(:draw_drafts, :handle_info, &draw_drafts/2)
    |> attach_hook(:settle_async, :handle_async, &settle_async/3)
    |> attach_hook(:surface_actions, :handle_info, &send_action/2)
    |> attach_hook(:secret_forms, :handle_info, &save_secret/2)
  end

  defp send_action({WardrikWeb.Surface, %{"action" => action}, data}, socket),
    do: {:halt, click(socket, action, data)}

  defp send_action(_message, socket), do: {:cont, socket}

  defp save_secret({SecretForm, form, secret, value}, socket) do
    scope = socket.assigns.scope
    input = Map.put(secret, "value", value)

    {:halt,
     start_async(socket, {__MODULE__, {:save_secret, form, secret}}, fn ->
       Wardrik.Scope.run(scope, "secrets.put", input)
     end)}
  end

  defp save_secret(_message, socket), do: {:cont, socket}

  defp click(socket, action, data) do
    message = name_message()
    id = "msg-" <> message

    asked = %{"id" => message, "action" => action}
    input = put_present(asked, "data_model", data)

    socket
    |> stream_insert(:items, %{
      "id" => id,
      "kind" => "user",
      "text" => describe_action(action),
      "sending" => true
    })
    |> run_async({:click, id}, "agent.ask", input)
  end

  defp describe_action(%{"userMessage" => message}) when is_binary(message), do: message
  defp describe_action(%{"name" => name}), do: "Clicked #{name}"

  @doc "Adds the limit to `input` that makes `agent.timeline` return the newest page of items."
  @spec limit_to_page(map()) :: map()
  def limit_to_page(input), do: Map.put(input, "limit", @page)

  @doc """
  Forgets which items the browser has, so the next `put_timeline/2` sends all of them.

  Call it before the page shows the timeline again after hiding it.
  """
  @spec forget_shown(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def forget_shown(socket), do: assign(socket, :shown, [])

  @doc """
  Shows the newest page of the conversation that `agent.timeline` returns for the input from
  `limit_to_page/1`. Sends the browser the items that are new or changed since the last call, and
  keeps the older items that the reader scrolled back to.

  It replaces every item in the browser in two cases:

    1. The page doesn't continue the items that the browser shows, for example after the
       conversation is cleared.
    2. The page holds the whole conversation, with `"more"` false, and an item that the browser
       shows is missing from it.

  The answers that finished streaming leave the page in the same update, since the items now hold
  them.
  """
  @spec put_timeline(Phoenix.LiveView.Socket.t(), map()) :: Phoenix.LiveView.Socket.t()
  def put_timeline(socket, %{"items" => items} = timeline) do
    page = Enum.map(items, &{&1["id"], :erlang.phash2(&1)})
    before = socket.assigns.shown

    socket = drop_finished(socket)

    case follow_on(before, page, timeline["more"]) do
      {:ok, older} ->
        changed = list_changed(items, page, before)

        socket
        |> assign(:shown, older ++ page)
        |> stream_items(changed, [])

      :error ->
        socket
        |> assign(shown: page, more: timeline["more"] == true)
        |> stream_items(items, reset: true)
    end
  end

  @doc """
  Shows one element of `agent.timeline`'s stream that `WardrikWeb.Follow` hands on with
  `on_event`: the newest page, the items that an event changed, the conversation cleared, or a
  piece of an answer as the model streams it.

  A streamed answer stays a draft until its run holds the finished text.
  """
  @spec put_change(map(), Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def put_change(%{"more" => _more} = page, socket), do: put_timeline(socket, page)

  def put_change(%{"cleared" => true}, socket) do
    socket
    |> assign(shown: [], more: false)
    |> stream_items([], reset: true)
  end

  def put_change(%{"delta" => %{"message" => id, "text" => text}}, socket) do
    socket
    |> update(:received, &Map.update(&1, id, text, fn received -> received <> text end))
    |> schedule_draw()
  end

  def put_change(%{"items" => items}, socket) do
    changed = Enum.map(items, &{&1["id"], :erlang.phash2(&1)})

    socket
    |> update(:shown, &replace_shown(&1, changed))
    |> drop_answered(items)
    |> stream_items(items, [])
  end

  defp replace_shown(shown, changed) do
    versions = Map.new(changed)
    known = MapSet.new(shown, &elem(&1, 0))
    kept = Enum.map(shown, fn {id, version} -> {id, Map.get(versions, id, version)} end)
    kept ++ Enum.reject(changed, &MapSet.member?(known, elem(&1, 0)))
  end

  defp drop_answered(socket, items) do
    items
    |> Enum.flat_map(&(&1["steps"] || []))
    |> Enum.filter(&match?(%{"type" => "text", "live" => false}, &1))
    |> Enum.map(&String.replace_prefix(&1["id"], "text-", ""))
    |> drop_drafts(socket)
  end

  defp drop_drafts([], socket), do: socket

  defp drop_drafts(answered, socket) do
    socket
    |> update(:received, &Map.drop(&1, answered))
    |> draw()
  end

  defp stream_items(socket, items, opts) do
    order = Enum.map(socket.assigns.shown, &elem(&1, 0))

    {surfaces, marked, updates} =
      socket
      |> choose_surfaces(opts)
      |> Surfaces.put_items(items, order: order)

    Enum.each(updates, fn {id, messages} ->
      send_update(WardrikWeb.Surface, id: id, messages: messages)
    end)

    linked =
      marked
      |> Enum.map(&link_sign_ins(socket, &1))
      |> mark_sealed(socket)

    socket
    |> assign(:surfaces, surfaces)
    |> stream(:items, linked, opts)
  end

  defp mark_sealed(items, socket) do
    owners =
      for %{"steps" => steps} <- items,
          step <- steps,
          %{"owner" => owner} <- [read_secret(step)],
          uniq: true,
          do: owner

    sealed = Enum.flat_map(owners, &list_sealed(socket.assigns.scope, &1))
    Enum.map(items, &mark_steps(&1, sealed))
  end

  defp list_sealed(scope, owner) do
    case Wardrik.Scope.run(scope, "secrets.list", %{"owner" => owner}) do
      {:ok, %{"secrets" => secrets}} -> Enum.map(secrets, &Map.put(&1, "owner", owner))
      {:error, _error} -> []
    end
  end

  defp mark_steps(item, []), do: item

  defp mark_steps(%{"steps" => steps} = item, sealed),
    do: %{item | "steps" => Enum.map(steps, &mark_step(&1, sealed))}

  defp mark_steps(item, _sealed), do: item

  defp mark_step(step, sealed) do
    case read_secret(step) do
      nil -> step
      secret -> Map.put(step, "sealed", Enum.any?(sealed, &same_secret?(&1, secret)))
    end
  end

  defp same_secret?(one, other) do
    fields = ["name", "purpose", "owner"]
    Map.take(one, fields) == Map.take(other, fields)
  end

  defp choose_surfaces(socket, opts) do
    case Keyword.get(opts, :reset, false) do
      true -> Surfaces.new()
      false -> socket.assigns.surfaces
    end
  end

  defp link_sign_ins(socket, %{"status" => "waiting", "interrupts" => [_ | _]} = item),
    do: Map.update!(item, "interrupts", fn asks -> Enum.map(asks, &link_sign_in(socket, &1)) end)

  defp link_sign_ins(_socket, item), do: item

  defp link_sign_in(socket, %{"reason" => "authorization", "id" => id} = interrupt) do
    input = Map.put(socket.assigns.input, "interrupt", id)

    case Wardrik.Scope.run(socket.assigns.scope, "agent.authorization", input) do
      {:ok, %{"url" => url}} -> Map.put(interrupt, "url", url)
      {:error, _error} -> interrupt
    end
  end

  defp link_sign_in(_socket, interrupt), do: interrupt

  defp drop_finished(%{assigns: %{finished: []}} = socket), do: socket

  defp drop_finished(socket) do
    socket
    |> update(:received, &Map.drop(&1, socket.assigns.finished))
    |> assign(:finished, [])
    |> draw()
  end

  defp follow_on([], [], _more), do: {:ok, []}
  defp follow_on(_before, [], _more), do: :error

  defp follow_on(before, [{first, _version} | _rest] = page, more) do
    {older, overlap} = Enum.split_while(before, &(elem(&1, 0) != first))
    ids = Enum.map(overlap, &elem(&1, 0))
    page_ids = Enum.map(page, &elem(&1, 0))
    continues = ids != [] and List.starts_with?(page_ids, ids)

    if continues and (older == [] or more == true), do: {:ok, older}, else: :error
  end

  defp list_changed(items, shown, before) do
    before = MapSet.new(before)

    items
    |> Enum.zip(shown)
    |> Enum.reject(fn {_item, version} -> version in before end)
    |> Enum.map(&elem(&1, 0))
  end

  @doc """
  Runs the page's `"ask"`, `"approve"`, `"deny"` or `"older"` event.

  The page sends `"ask"`, `"approve"` and `"deny"` to the agent in the background, and loads the
  conversation again once the agent has them. An error goes to the flash. `"older"` adds the items
  before the oldest item that the browser shows.
  """
  @spec handle_event(String.t(), map(), Phoenix.LiveView.Socket.t()) ::
          Phoenix.LiveView.Socket.t()
  def handle_event("ask", %{"content" => content}, socket), do: ask(socket, content, %{})

  def handle_event("approve", %{"interrupt" => id} = params, socket) do
    input =
      %{"interrupt" => id}
      |> put_present("note", params["note"])
      |> put_present("phrase", params["phrase"])

    run_async(socket, {:approve, id}, "agent.approve", input)
  end

  def handle_event("deny", %{"interrupt" => id} = params, socket) do
    input = put_present(%{"interrupt" => id}, "reason", params["reason"])
    run_async(socket, {:deny, id}, "agent.deny", input)
  end

  def handle_event(
        "older",
        _params,
        %{assigns: %{more: true, shown: [{oldest, _version} | _]}} = socket
      ) do
    input =
      socket.assigns.input
      |> limit_to_page()
      |> Map.put("before", oldest)

    case Wardrik.Scope.run(socket.assigns.scope, "agent.timeline", input) do
      {:ok, timeline} -> put_older(socket, timeline)
      {:error, error} -> put_flash(socket, :error, error.message)
    end
  end

  def handle_event("older", _params, socket), do: socket

  @doc """
  Sends `content` to the page's agent, and adds `extra` to the input, such as
  `%{"context" => "The person is on the MCP servers page."}`. The page shows only `content`. The
  `"ask"` event calls this function with an empty `extra`.
  """
  @spec ask(Phoenix.LiveView.Socket.t(), String.t(), map()) :: Phoenix.LiveView.Socket.t()
  def ask(socket, content, extra) do
    case String.trim(content) do
      "" ->
        socket

      content ->
        message = name_message()
        id = "msg-" <> message
        input = Map.merge(extra, %{"id" => message, "content" => content})

        socket
        |> stream_insert(:items, %{
          "id" => id,
          "kind" => "user",
          "text" => content,
          "at" => DateTime.to_iso8601(DateTime.utc_now()),
          "sending" => true
        })
        |> push_event("composer:sent", %{})
        |> run_async({:ask, id, content}, "agent.ask", input)
    end
  end

  @doc """
  Shows the items before the oldest item that the browser shows. `timeline` is the answer of
  `agent.timeline` when it's called with `"before"` set to that item's ID.
  """
  @spec put_older(Phoenix.LiveView.Socket.t(), map()) :: Phoenix.LiveView.Socket.t()
  def put_older(socket, %{"items" => items} = timeline) do
    older = Enum.map(items, &{&1["id"], :erlang.phash2(&1)})

    oldest_last = Enum.reverse(items)

    socket
    |> assign(shown: older ++ socket.assigns.shown, more: timeline["more"] == true)
    |> stream_items(oldest_last, at: 0)
  end

  defp run_async(socket, action, id, input) do
    %{scope: scope, input: page} = socket.assigns
    input = Map.merge(page, input)
    start_async(socket, {__MODULE__, action}, fn -> Wardrik.Scope.run(scope, id, input) end)
  end

  defp settle_async({__MODULE__, action}, result, socket),
    do: {:halt, settle(socket, action, result)}

  defp settle_async(_name, _result, socket), do: {:cont, socket}

  defp settle(socket, action, {:ok, {:ok, _answer}}) do
    send(self(), {WardrikWeb.Follow, :reload})

    socket
    |> clear_flash()
    |> confirm(action)
  end

  defp settle(socket, action, {:ok, {:error, error}}), do: undo(socket, action, error.message)

  defp settle(socket, {:save_secret, _form, _secret} = action, {:exit, _reason}),
    do: undo(socket, action, "Saving the secret failed. Try again.")

  defp settle(socket, action, {:exit, _reason}),
    do: undo(socket, action, "Sending to the agent failed. Try again.")

  defp confirm(socket, {:ask, _id, _content}), do: socket
  defp confirm(socket, {:click, _id}), do: socket

  defp confirm(socket, {:save_secret, form, secret}) do
    SecretForm.confirm(form)

    action = %{
      "name" => "secret_saved",
      "surfaceId" => form,
      "sourceComponentId" => "save",
      "timestamp" => DateTime.to_iso8601(DateTime.utc_now()),
      "context" => secret,
      "userMessage" => "Saved #{secret["name"]}."
    }

    click(socket, action, nil)
  end

  defp confirm(socket, {:approve, _interrupt}), do: put_flash(socket, :info, "Approved.")
  defp confirm(socket, {:deny, _interrupt}), do: put_flash(socket, :info, "Rejected.")

  defp undo(socket, {:ask, id, content}, why) do
    socket
    |> stream_delete(:items, %{"id" => id})
    |> push_event("composer:unsent", %{content: content})
    |> put_flash(:error, why)
  end

  defp undo(socket, {:click, id}, why) do
    socket
    |> stream_delete(:items, %{"id" => id})
    |> put_flash(:error, why)
  end

  defp undo(socket, {:save_secret, form, _secret}, why) do
    SecretForm.refuse(form, why)
    socket
  end

  defp undo(socket, {_decision, interrupt}, why) do
    socket
    |> push_event("timeline:undecided", %{interrupt: interrupt})
    |> put_flash(:error, why)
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

  defp name_message do
    bytes = :crypto.strong_rand_bytes(12)
    "msg_" <> Base.url_encode64(bytes, padding: false)
  end

  defp put_present(map, _key, value) when value in [nil, ""], do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)

  @doc """
  Adds a streamed piece of an answer. A complete answer stays until `put_timeline/2` shows the items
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

  `chat` shows it as a chat: no run headers, costs or models. The agent's thinking and tool calls
  fold into one line between the pieces of its answer. `WardrikWeb.Timeline.Chunk` groups the
  thinking and tool calls into those lines. A call that failed, a surface and a call that waits
  for a person always show.
  """
  attr :items, :any, required: true, doc: "The page's `@streams.items`."
  attr :more, :boolean, default: false, doc: "Whether older items remain: the page's `@more`."
  attr :chat, :boolean, default: false

  attr :timezone, :string,
    default: "Etc/UTC",
    doc: "The deployment's time zone: the page's `@timezone`."

  attr :empty, :string, default: "No messages yet."

  attr :run_path, :any,
    default: nil,
    doc: "In a chat, a function from a run's ID to the path of the page with the whole run."

  @spec timeline(map()) :: Phoenix.LiveView.Rendered.t()
  def timeline(assigns) do
    ~H"""
    <div
      class={["timeline", @chat && "chat"]}
      id="timeline"
      phx-update="stream"
      phx-viewport-top={@more && "older"}
    >
      <.item
        :for={{id, item} <- @items}
        id={id}
        item={item}
        chat={@chat}
        timezone={@timezone}
        run_path={@run_path}
      />
      <div class="card empty" id="timeline-empty">{@empty}</div>
    </div>
    <div id="timeline-end" phx-hook="FollowEnd" hidden></div>
    """
  end

  @doc "One item of a conversation: a person's message, or a run with its steps."
  attr :id, :string, required: true
  attr :item, :map, required: true
  attr :chat, :boolean, required: true
  attr :timezone, :string, default: "Etc/UTC"
  attr :run_path, :any, default: nil

  @spec item(map()) :: Phoenix.LiveView.Rendered.t()
  def item(%{item: %{"kind" => "user"}} = assigns) do
    ~H"""
    <article id={@id} class={["msg user", @item["sending"] && "sending"]}>
      <header :if={!@chat}>
        <b>{@item["sender"] || "user"}</b><.local_time
          id={"#{@id}-at"}
          at={@item["at"]}
          zone={@timezone}
        />
      </header>
      <div class="text">{@item["text"]}</div>
      <.local_time :if={@chat} id={"#{@id}-at"} at={@item["at"]} zone={@timezone} class="when" />
    </article>
    """
  end

  def item(%{item: %{"kind" => "run"}, chat: true} = assigns) do
    steps = assigns.item["steps"] || []
    assigns = assign(assigns, chunks: Chunk.list(steps), answer: Chunk.join_answer(steps))

    ~H"""
    <article id={@id} class="msg">
      <.chunk
        :for={[{_step, index} | _rest] = chunk <- @chunks}
        :key={index}
        id={"#{@id}-step-#{index}"}
        item={@id}
        chunk={chunk}
      />
      <.outcome item={@item} />
      <footer class="said-at">
        <.local_time id={"#{@id}-at"} at={@item["started_at"]} zone={@timezone} class="when" />
        <button
          :if={@answer != "" and @item["status"] != "running"}
          type="button"
          class="copy"
          data-copy={@answer}
          title="Copy the answer as Markdown"
        >Copy</button>
        <.link :if={@run_path} class="to-run" navigate={open_run(@run_path, @item)}>Open the run</.link>
      </footer>
    </article>
    """
  end

  def item(%{item: %{"kind" => "run"}} = assigns) do
    ~H"""
    <article id={@id} class="msg">
      <header>
        <span><b>Run</b> <span :if={@item["model"]} class="mono">{@item["model"]}</span></span>
        <span class="actions">
          <span>{micro_usd(@item["cost_micro_usd"])}</span>
          <.local_time id={"#{@id}-at"} at={@item["started_at"]} zone={@timezone} />
          <.status value={@item["status"]} />
        </span>
      </header>
      <.step
        :for={{step, index} <- Enum.with_index(@item["steps"] || [])}
        :key={index}
        id={"#{@id}-step-#{index}"}
        step={step}
      />
      <.outcome item={@item} />
    </article>
    """
  end

  defp open_run(run_path, %{"id" => id}) do
    id
    |> String.replace_prefix("run-", "")
    |> run_path.()
  end

  attr :item, :map, required: true

  # The run's error, and the calls that wait for a person.
  defp outcome(assigns) do
    ~H"""
    <div :if={@item["error"]} class="step failure">
      <span class="pill error">error</span> {@item["error"]}
    </div>
    <.ask
      :for={interrupt <- @item["interrupts"] || []}
      :if={@item["status"] == "waiting"}
      interrupt={interrupt}
    />
    """
  end

  @doc """
  The name a person reads for tool `name`: an MCP tool's `server__tool` as `server/tool`, the
  name that policies use.
  """
  @spec tool_name(String.t() | nil) :: String.t()
  def tool_name(nil), do: "a tool"
  def tool_name(name), do: String.replace(name, "__", "/", global: false)

  @doc """
  Says what a waiting call waits on a person for, to follow "waiting for": approval to use a
  tool, to call the model or to go over a budget, or word on whether to run a call lost in a crash
  again.
  """
  attr :interrupt, :map, required: true

  @spec waiting_for(map()) :: Phoenix.LiveView.Rendered.t()
  def waiting_for(%{interrupt: %{"reason" => "model_approval"}} = assigns),
    do: ~H"your approval to call the model"

  def waiting_for(%{interrupt: %{"reason" => "ceiling_approval"}} = assigns),
    do: ~H"your approval to go over its budget"

  def waiting_for(%{interrupt: %{"reason" => "in_doubt"}} = assigns),
    do: ~H|you to say whether to run <code>{tool_name(@interrupt["name"])}</code> again|

  def waiting_for(assigns),
    do: ~H|your approval to use <code>{tool_name(@interrupt["name"])}</code>|

  defp describe_sign_in(nil),
    do: %{title: "Connect an account", need: "The agent needs one of your accounts."}

  defp describe_sign_in(tool) do
    [server | _rest] = String.split(tool, "__", parts: 2)
    %{title: "Connect #{server}", need: "The agent needs your #{server} account."}
  end

  @doc """
  The box to write a message in. Enter sends it and Shift+Enter starts a new line. On a
  touchscreen, Enter starts a new line and the Send button sends it. The box empties once the
  message is sent. A message that isn't sent yet stays in the box when the page loads again in the
  same browser tab.

  In a chat, a button above the box scrolls to the newest message. It shows while the reader is
  further up.

  Each `:link` slot is a link in a Details menu on the box's line, such as the agent's runs or
  files, so they are a tap away while chatting. The menu shows only when there are links.
  """
  attr :placeholder, :string, default: "Send a message"

  slot :link, doc: "a link in the Details menu" do
    attr :navigate, :string, required: true
  end

  @spec composer(map()) :: Phoenix.LiveView.Rendered.t()
  def composer(assigns) do
    ~H"""
    <form class="composer" phx-submit="ask">
      <button
        type="button"
        id="jump-to-end"
        class="jump"
        phx-hook="JumpToEnd"
        phx-mounted={JS.ignore_attributes(["hidden"])}
        hidden
      >Jump to latest ↓</button>
      <button
        :if={@link != []}
        type="button"
        class="btn composer-details"
        popovertarget="composer-details"
        aria-label="Details"
        title="Details"
      >
        <svg viewBox="0 0 24 24" width="18" height="18" fill="currentColor" aria-hidden="true">
          <circle cx="5" cy="12" r="2" /><circle cx="12" cy="12" r="2" /><circle
            cx="19"
            cy="12"
            r="2"
          />
        </svg>
      </button>
      <nav :if={@link != []} id="composer-details" class="composer-menu" popover aria-label="Details">
        <.link :for={link <- @link} navigate={link.navigate}>
          {render_slot(link)}
        </.link>
      </nav>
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

  @doc """
  Markdown rendered as HTML. Raw HTML and unsafe links in it are dropped. A table wider than the
  page scrolls sideways in its own box, and a block of code has a button that copies it.
  """
  attr :text, :string, required: true

  @spec markdown(map()) :: Phoenix.LiveView.Rendered.t()
  def markdown(assigns) do
    html =
      assigns.text
      |> MDEx.to_html!(@markdown)
      |> scroll_tables()
      |> add_copy_buttons()

    assigns = assign(assigns, :html, html)

    ~H"""
    <div class="text md">{Phoenix.HTML.raw(@html)}</div>
    """
  end

  defp scroll_tables(html) do
    html
    |> String.replace("<table>", ~s(<div class="table-scroll"><table>))
    |> String.replace("</table>", "</table></div>")
  end

  @copy_code ~s(<div class="code-block"><button type="button" class="copy" data-copy-code>Copy</button><pre)

  defp add_copy_buttons(html) do
    html
    |> String.replace("<pre", @copy_code)
    |> String.replace("</pre>", "</pre></div>")
  end

  attr :id, :string, required: true
  attr :item, :string, required: true
  attr :chunk, :list, required: true

  # A chunk of a run in a chat: a piece of the answer, a rejected call, or work folded into a line.
  defp chunk(%{chunk: [{%{"type" => "text"}, _index}]} = assigns), do: show_alone(assigns)

  defp chunk(%{chunk: [{%{"type" => "decision", "decision" => decision}, _index}]} = assigns)
       when decision != "approved",
       do: show_alone(assigns)

  defp chunk(assigns) do
    ~H"""
    <div class="step work">
      <details id={@id} phx-mounted={JS.ignore_attributes(["open"])}>
        <summary>{Chunk.describe(@chunk)}</summary>
        <div class="calls">
          <.call
            :for={{step, index} <- @chunk}
            :key={index}
            id={"#{@item}-call-#{index}"}
            step={step}
          />
        </div>
      </details>
      <.extras :for={{step, index} <- @chunk} :key={index} id={"#{@item}-step-#{index}"} step={step} />
    </div>
    """
  end

  defp show_alone(%{chunk: [{step, _index}]} = assigns) do
    assigns = assign(assigns, :step, step)
    ~H"<.step id={@id} step={@step} />"
  end

  attr :id, :string, required: true
  attr :step, :map, required: true

  # One step of folded work in a row that opens to its details.
  defp call(%{step: %{"type" => "thinking"}} = assigns) do
    ~H"""
    <details class="call" id={@id} phx-mounted={JS.ignore_attributes(["open"])}>
      <summary><span class="name">Thinking</span></summary>
      <div class="text thought">{@step["text"]}</div>
    </details>
    """
  end

  defp call(%{step: %{"type" => "decision"}} = assigns) do
    ~H"""
    <div class="call plain">
      {Chunk.describe_decision(@step)}
      <div :if={@step["note"]} class="said">{@step["note"]}</div>
    </div>
    """
  end

  defp call(%{step: %{"type" => "tool"}} = assigns) do
    ~H"""
    <details class="call" id={@id} phx-mounted={JS.ignore_attributes(["open"])}>
      <summary>
        <code class="name">{Chunk.name_step(@step)}</code><.status value={@step["status"]} />
      </summary>
      <.json value={%{"arguments" => @step["arguments"], "result" => @step["result"]}} />
    </details>
    """
  end

  defp call(assigns) do
    ~H"""
    <details class="call" id={@id} phx-mounted={JS.ignore_attributes(["open"])}>
      <summary>
        <code class="name">{Chunk.name_step(@step)}</code><span class="sub">{@step["tools"]} tool calls</span><.status value={
          @step["status"]
        } />
      </summary>
      <div :if={@step["prompt"]} class="text">{@step["prompt"]}</div>
      <div :if={@step["answer"]} class="text">{@step["answer"]}</div>
    </details>
    """
  end

  attr :id, :string, required: true
  attr :step, :map, required: true

  # What a step shows the person whether or not its details are open.
  defp extras(assigns) do
    assigns =
      assign(assigns,
        sign_in: describe_sign_in_surface(assigns.id, assigns.step["result"]),
        secret: read_secret(assigns.step)
      )

    ~H"""
    <div :if={@step["error"]} class="sub">{@step["error"]}</div>
    <.live_component
      :if={@sign_in}
      module={WardrikWeb.Surface}
      id={"#{@id}-sign-in"}
      messages={@sign_in}
    />
    <.live_component
      :if={@secret}
      module={SecretForm}
      id={"#{@id}-secret"}
      secret={@secret}
      sealed={@step["sealed"] == true}
    />
    <.live_component
      :for={drawn <- Map.get(@step, "drawn", [])}
      :key={drawn["id"]}
      module={WardrikWeb.Surface}
      id={drawn["id"]}
      messages={drawn["messages"]}
    />
    <p :for={changed <- Map.get(@step, "changed", [])} :key={changed} class="sub">
      Changed {changed} above.
    </p>
    """
  end

  attr :id, :string, required: true
  attr :step, :map, required: true

  defp step(%{step: %{"type" => "text"}} = assigns) do
    ~H"""
    <div class="step"><.markdown text={@step["text"]} /></div>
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
      <.extras id={@id} step={@step} />
      <details id={"#{@id}-calls"} phx-mounted={JS.ignore_attributes(["open"])}>
        <summary>Arguments and result</summary>
        <.json value={%{"arguments" => @step["arguments"], "result" => @step["result"]}} />
      </details>
    </div>
    """
  end

  defp step(%{step: %{"type" => "decision"}} = assigns) do
    assigns = assign(assigns, :said, assigns.step["note"] || assigns.step["reason"])

    ~H"""
    <div class={"step decision #{@step["decision"]}"}>
      <div class="tool">
        <span class="sub">{Chunk.describe_decision(@step)}</span>
      </div>
      <div :if={@said} class="said">{@said}</div>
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

  defp describe_sign_in_surface(
         id,
         %{"authorization" => %{"url" => url} = authorization} = result
       ) do
    name = name_account(result)
    surface = "#{id}-sign-in"

    why =
      "Sign in with your account, so that agents can use #{name}. The link works for 15 minutes."

    components = [
      %{"id" => "root", "component" => "Card", "child" => "body"},
      %{"id" => "body", "component" => "Column", "children" => ["title", "why", "actions"]},
      %{"id" => "title", "component" => "Text", "text" => "**Sign in to #{name}**"},
      %{
        "id" => "why",
        "component" => "Text",
        "variant" => "caption",
        "text" => why <> ask_code(authorization)
      },
      %{"id" => "actions", "component" => "Row", "children" => ["signIn"]},
      %{
        "id" => "signIn",
        "component" => "Button",
        "variant" => "primary",
        "child" => "label",
        "action" => %{"functionCall" => %{"@call" => "openUrl", "args" => %{"url" => url}}}
      },
      %{"id" => "label", "component" => "Text", "text" => "Sign in to #{name}"}
    ]

    [
      %{"version" => "1.0", "createSurface" => %{"surfaceId" => surface, "catalogId" => @basic}},
      %{
        "version" => "1.0",
        "updateComponents" => %{"surfaceId" => surface, "components" => components}
      }
    ]
  end

  defp describe_sign_in_surface(_id, _result), do: nil

  defp read_secret(%{"name" => "secret_request", "result" => %{"secret" => secret}}), do: secret
  defp read_secret(_step), do: nil

  defp name_account(%{"server" => server}) when is_binary(server), do: server
  defp name_account(%{"provider" => provider}) when is_binary(provider), do: provider
  defp name_account(_result), do: "the account"

  defp ask_code(%{"code" => code}) when is_binary(code), do: " Enter the code `#{code}` there."
  defp ask_code(_authorization), do: ""

  # Arguments a person can read at a glance: a few short values, none of them nested.
  defp plain?(arguments) when is_map(arguments) and map_size(arguments) in 1..6,
    do: Enum.all?(arguments, fn {_key, value} -> short?(value) end)

  defp plain?(_arguments), do: false

  defp short?(value) when is_binary(value), do: String.length(value) <= 300
  defp short?(value), do: is_number(value) or is_boolean(value)

  attr :interrupt, :map, required: true

  defp ask(%{interrupt: %{"reason" => "authorization"}} = assigns) do
    assigns = assign(assigns, :sign_in, describe_sign_in(assigns.interrupt["name"]))

    ~H"""
    <div
      class="ask sign-in"
      data-interrupt={@interrupt["id"]}
      data-undecided={JS.remove_class("deciding")}
    >
      <div class="why">{@sign_in.title}</div>
      <div class="sub">
        {@sign_in.need} Once you connect it, the agent goes on by itself.
      </div>
      <p :if={!@interrupt["url"]} class="sub">
        Only the person that the agent works for can connect the account.
      </p>
      <p class="deciding-note" role="status">Sending your decision…</p>
      <div class="actions">
        <a
          :if={@interrupt["url"]}
          class="btn primary"
          href={@interrupt["url"]}
          target="_blank"
          rel="noopener"
        >{@sign_in.title}</a>
        <button
          class="btn danger"
          type="button"
          phx-click={
            JS.push("deny", value: %{interrupt: @interrupt["id"]})
            |> JS.add_class("deciding", to: {:closest, ".ask"})
          }
        >Reject</button>
      </div>
    </div>
    """
  end

  defp ask(assigns) do
    ~H"""
    <div
      class="ask"
      data-interrupt={@interrupt["id"]}
      data-undecided={JS.remove_class("deciding")}
    >
      <div class="why">
        {@interrupt["message"] || "Allow #{tool_name(@interrupt["name"])}?"}
      </div>
      <div class="sub">
        Waiting for <.waiting_for interrupt={@interrupt} />.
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
      <p class="deciding-note" role="status">Sending your decision…</p>
      <form phx-submit={JS.push("approve") |> JS.add_class("deciding", to: {:closest, ".ask"})}>
        <input type="hidden" name="interrupt" value={@interrupt["id"]} />
        <.phrase interrupt={@interrupt} />
        <input type="text" name="note" placeholder="Note (optional)" aria-label="Note" />
        <button class="btn primary">Approve</button>
        <button
          class="btn danger"
          type="button"
          phx-click={
            JS.push("deny", value: %{interrupt: @interrupt["id"]})
            |> JS.add_class("deciding", to: {:closest, ".ask"})
          }
        >Reject</button>
      </form>
    </div>
    """
  end
end
