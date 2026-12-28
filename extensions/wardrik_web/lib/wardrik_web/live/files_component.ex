defmodule WardrikWeb.FilesComponent do
  @moduledoc false

  # Shows and edits a set of files. `source` says which: `of` is the input that names whose they
  # are, `list`, `read`, `search`, `put` and `delete` are the operations on them, and `about` is
  # what the page says before someone picks one. The list shows AGENTS.md first, then the other
  # files, the most recently written first.

  use Phoenix.LiveComponent

  import WardrikWeb.Components
  import WardrikWeb.Document

  alias Phoenix.LiveView.JS

  @max_bytes 4 * 1024 * 1024

  @impl true
  def mount(socket) do
    socket =
      socket
      |> assign(files: nil, file: nil, opened: nil, missing: nil)
      |> assign(query: "", hits: nil, refused: [])
      |> show()
      |> allow_upload(:files,
        accept: :any,
        max_entries: 20,
        max_file_size: @max_bytes,
        auto_upload: true,
        progress: &receive_upload/3
      )

    {:ok, socket}
  end

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)
    path = socket.assigns.path

    if socket.assigns.files == nil or socket.assigns.opened != path,
      do: {:ok, load(socket)},
      else: {:ok, socket}
  end

  defp show(socket), do: assign(socket, mode: :view, draft: nil, problem: nil, new_path: "")

  defp load(socket) do
    case run(socket, :list, %{}) do
      {:ok, %{"files" => files}} ->
        socket
        |> assign(:files, sort_files(files))
        |> show()
        |> open()

      {:error, error} ->
        socket
        |> assign(files: [], opened: socket.assigns.path)
        |> flash(:error, error.message)
    end
  end

  defp sort_files(files) do
    {pinned, rest} =
      files
      |> Enum.sort_by(& &1["path"])
      |> Enum.split_with(&(&1["path"] == "AGENTS.md"))

    recent = Enum.sort_by(rest, &read_at/1, {:desc, DateTime})
    pinned ++ recent
  end

  defp read_at(file) do
    {:ok, at, _offset} = DateTime.from_iso8601(file["at"])
    at
  end

  defp open(%{assigns: %{path: nil}} = socket),
    do: assign(socket, file: nil, missing: nil, opened: nil)

  defp open(%{assigns: %{path: path}} = socket) do
    case run(socket, :read, %{"path" => path}) do
      {:ok, %{"file" => entry, "content" => content}} ->
        file = Map.put(entry, "content", content)
        assign(socket, file: file, missing: nil, opened: path)

      {:error, error} ->
        assign(socket, file: nil, missing: error.message, opened: path)
    end
  end

  defp run(socket, operation, input) do
    %{scope: scope, source: source} = socket.assigns
    Wardrik.Scope.run(scope, Map.fetch!(source, operation), Map.merge(input, source.of))
  end

  @impl true
  def handle_event("search", %{"query" => query}, socket) do
    socket = assign(socket, :query, query)

    case search(socket, String.trim(query)) do
      {:ok, hits} -> {:noreply, assign(socket, :hits, hits)}
      {:error, error} -> {:noreply, flash(socket, :error, error.message)}
    end
  end

  def handle_event("edit", _params, socket),
    do: {:noreply, assign(socket, mode: :edit, draft: socket.assigns.file["content"])}

  def handle_event("new", _params, socket) do
    socket = show(socket)
    {:noreply, assign(socket, mode: :new, draft: "")}
  end

  def handle_event("view", _params, socket), do: {:noreply, show(socket)}

  def handle_event("latest", _params, socket), do: {:noreply, load(socket)}

  def handle_event("draft", params, socket) do
    path = params["path"] || socket.assigns.new_path
    {:noreply, assign(socket, draft: params["content"], new_path: path)}
  end

  def handle_event(
        "save",
        %{"content" => content},
        %{assigns: %{mode: :edit, file: file}} = socket
      ) do
    input = %{"path" => file["path"], "content" => content, "version" => file["version"]}

    case run(socket, :put, input) do
      {:ok, _entry} -> {:noreply, finish(socket, "Saved #{file["path"]}.")}
      {:error, error} -> {:noreply, assign(socket, draft: content, problem: error)}
    end
  end

  def handle_event("save", %{"path" => path, "content" => content}, socket) do
    case create(socket, path, content) do
      {:ok, entry} ->
        socket =
          socket
          |> load()
          |> flash(:info, "Created #{entry["path"]}.")
          |> push_patch(to: socket.assigns.link.(entry["path"]))

        {:noreply, socket}

      {:error, error} ->
        {:noreply, assign(socket, draft: content, new_path: path, problem: error)}
    end
  end

  def handle_event("delete", _params, %{assigns: %{file: file}} = socket) do
    case run(socket, :delete, %{"path" => file["path"]}) do
      {:ok, _none} ->
        socket =
          socket
          |> assign(files: nil)
          |> flash(:info, "Deleted #{file["path"]}.")
          |> push_patch(to: socket.assigns.link.(nil))

        {:noreply, socket}

      {:error, error} ->
        {:noreply, flash(socket, :error, error.message)}
    end
  end

  def handle_event("upload", _params, socket), do: {:noreply, assign(socket, :refused, [])}

  def handle_event("dismiss", %{"ref" => ref}, socket),
    do: {:noreply, cancel_upload(socket, :files, ref)}

  defp search(_socket, ""), do: {:ok, nil}

  defp search(socket, query) do
    with {:ok, %{"hits" => hits}} <-
           run(socket, :search, %{"query" => query, "limit" => 20}),
         do: {:ok, hits}
  end

  defp finish(socket, done) do
    socket
    |> load()
    |> flash(:info, done)
  end

  # Writing without a version writes over a file that's there, so look for one first.
  defp create(socket, path, content) do
    case run(socket, :read, %{"path" => path}) do
      {:ok, _file} ->
        {:error, Wardrik.Error.new(:conflict, "There's already a file at #{path}.")}

      {:error, %{type: :not_found}} ->
        run(socket, :put, %{"path" => path, "content" => content})

      {:error, error} ->
        {:error, error}
    end
  end

  defp receive_upload(:files, %{done?: false}, socket), do: {:noreply, socket}

  defp receive_upload(:files, entry, socket) do
    content = consume_uploaded_entry(socket, entry, &{:ok, File.read!(&1.path)})

    case upload(socket, entry.client_name, content) do
      {:ok, _entry} -> {:noreply, finish(socket, "Uploaded #{entry.client_name}.")}
      {:error, error} -> {:noreply, update(socket, :refused, &(&1 ++ [error.message]))}
    end
  end

  defp upload(socket, name, content) do
    if String.valid?(content),
      do: create(socket, name, content),
      else: {:error, Wardrik.Error.new(:invalid_request, "#{name} isn't a text file.")}
  end

  defp describe_error(:too_large), do: "is larger than 4 MiB"
  defp describe_error(:too_many_files), do: "Upload at most 20 files at a time."
  defp describe_error(_other), do: "didn't upload"

  @impl true
  def render(assigns) do
    ~H"""
    <div class="files">
      <div class="card">
        <header>
          Files
          <span class="actions">
            <form id="upload-form" phx-change="upload" phx-target={@myself}>
              <label class="btn small">Upload<.live_file_input
                upload={@uploads.files}
                class="file-input"
              /></label>
            </form>
            <button class="btn small primary" phx-click="new" phx-target={@myself}>New</button>
          </span>
        </header>
        <form
          id="file-search"
          class="file-search"
          phx-change="search"
          phx-submit="search"
          phx-target={@myself}
        >
          <input
            type="search"
            name="query"
            value={@query}
            placeholder="Search files"
            aria-label="Search files"
            phx-debounce="300"
          />
        </form>
        <p :for={error <- upload_errors(@uploads.files)} class="sub bad file-problem">
          {describe_error(error)}
        </p>
        <%= for entry <- @uploads.files.entries, error <- upload_errors(@uploads.files, entry) do %>
          <p class="sub bad file-problem">
            {entry.client_name} {describe_error(error)}.
            <button
              type="button"
              class="btn small"
              phx-click="dismiss"
              phx-value-ref={entry.ref}
              phx-target={@myself}
            >Dismiss</button>
          </p>
        <% end %>
        <p :for={reason <- @refused} class="sub bad file-problem" role="alert">{reason}</p>
        <nav class="file-list" aria-label="Files">
          <%= if @hits do %>
            <.link
              :for={hit <- @hits}
              patch={@link.(hit["path"])}
              class={hit["path"] == @path && "on"}
            >
              <code>{hit["path"]}</code>
              <span class="sub">{hit["excerpt"]}</span>
            </.link>
          <% else %>
            <.link
              :for={file <- @files || []}
              patch={@link.(file["path"])}
              class={file["path"] == @path && "on"}
            >
              <code>{file["path"]}</code>
              <span class="sub">{ago(file["at"])} · {bytes(file["bytes"])}</span>
            </.link>
          <% end %>
        </nav>
        <div :if={@hits == []} class="empty">No file matches.</div>
        <div :if={@files == [] and !@hits} class="empty">No files yet.</div>
      </div>

      <.editor
        :if={@mode != :view}
        file={@file}
        mode={@mode}
        draft={@draft}
        new_path={@new_path}
        problem={@problem}
        target={@myself}
      />

      <article :if={@mode == :view and @file} class="card">
        <header>
          <span class="file-name">
            <code>{@file["path"]}</code>
            <span class="sub" title={@file["at"]}>
              {ago(@file["at"])}<span :if={@file["by"]}> by {@file["by"]}</span>
            </span>
          </span>
          <span class="actions">
            <button class="btn small" phx-click="edit" phx-target={@myself}>Edit</button>
            <button
              class="btn small danger"
              phx-click="delete"
              phx-target={@myself}
              data-confirm={"Delete #{@file["path"]}? This can't be undone."}
            >Delete</button>
          </span>
        </header>
        <div class="body">
          <.document path={@file["path"]} content={@file["content"]} link={@link} />
        </div>
      </article>

      <div :if={@mode == :view and !@file} class="card">
        <div class="empty">
          {@missing || @source.about}
        </div>
      </div>
    </div>
    """
  end

  defp describe_problem(%{type: :conflict}, :edit),
    do:
      "This file changed while you were editing it, so nothing was saved. Your text is still here."

  defp describe_problem(error, _mode), do: error.message

  attr :file, :map, required: true
  attr :mode, :atom, required: true
  attr :draft, :string, required: true
  attr :new_path, :string, required: true
  attr :problem, :any, required: true
  attr :target, :any, required: true

  defp editor(assigns) do
    ~H"""
    <form id="file-form" class="card" phx-change="draft" phx-submit="save" phx-target={@target}>
      <header>
        <code :if={@mode == :edit}>{@file["path"]}</code>
        <span :if={@mode == :new}>New file</span>
        <span class="actions">
          <button type="button" class="btn small" phx-click="view" phx-target={@target}>Cancel</button>
          <button class="btn small primary" phx-disable-with="Saving…">Save</button>
        </span>
      </header>
      <div class="body">
        <div :if={@problem} class="flash error" role="alert">
          {describe_problem(@problem, @mode)}
          <button
            :if={@mode == :edit and @problem.type == :conflict}
            type="button"
            class="btn small"
            phx-click="latest"
            phx-target={@target}
            data-confirm="Open the latest version? What you typed is lost."
          >Open the latest</button>
        </div>
        <div :if={@mode == :new} class="field">
          <label for="file-path">Path</label>
          <input
            id="file-path"
            name="path"
            value={@new_path}
            placeholder="notes/launch.md"
            required
            autofocus
          />
        </div>
        <textarea
          name="content"
          class="file-editor"
          aria-label="Content"
          spellcheck="true"
          phx-debounce="500"
          phx-mounted={JS.ignore_attributes(["style"])}
        >{Phoenix.HTML.Form.normalize_value("textarea", @draft)}</textarea>
      </div>
    </form>
    """
  end
end
