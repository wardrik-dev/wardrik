defmodule WardrikDaemon.Web.HealthLive do
  @moduledoc false
  use Phoenix.LiveView

  import WardrikWeb.Components

  alias WardrikDaemon.Allowed
  alias WardrikDaemon.Doctor
  alias WardrikDaemon.EnvFile
  alias WardrikDaemon.RequiredSecrets

  @owner "deployment"
  @order %{fail: 0, warn: 1, ok: 2}

  @impl true
  def mount(_params, _session, socket) do
    socket =
      assign(socket,
        page_title: "Health",
        daemon: socket.endpoint.config(:daemon),
        checks: nil,
        missing: [],
        held: [],
        restart: [],
        error: nil
      )

    case Allowed.check_authorized(socket.assigns.scope, "config.read", {:deployment, "config"}) do
      :ok -> {:ok, load(socket)}
      {:error, error} -> {:ok, assign(socket, error: error.message)}
    end
  end

  defp load(socket) do
    if connected?(socket) do
      socket
      |> list_missing()
      |> check()
    else
      socket
    end
  end

  # A check can wait on a service that doesn't answer.
  defp check(%{assigns: %{daemon: %{env: env}, held: held}} = socket) do
    socket
    |> assign(:checks, nil)
    |> start_async(:checks, fn -> Doctor.run(env, held: held) end)
  end

  defp list_missing(%{assigns: %{daemon: daemon, scope: scope}} = socket) do
    case Wardrik.run(scope, "secrets.list", %{"owner" => @owner}) do
      {:ok, %{"secrets" => secrets}} ->
        saved = EnvFile.load(daemon.dirs.env_file, daemon.env)
        held = Enum.map(secrets, & &1["name"]) ++ Map.keys(saved)
        missing = RequiredSecrets.list_missing(daemon.dirs, held)
        assign(socket, held: held, missing: missing)

      {:error, _hidden} ->
        socket
    end
  end

  @impl true
  def handle_async(:checks, {:ok, checks}, socket),
    do: {:noreply, assign(socket, :checks, Enum.sort_by(checks, &rank/1))}

  def handle_async(:checks, {:exit, _reason}, socket),
    do:
      {:noreply,
       socket
       |> assign(:checks, [])
       |> put_flash(:error, "The checks stopped before they finished. Run them again.")}

  defp rank({status, _name, _found}), do: @order[status]

  @impl true
  def handle_event("check", _params, socket), do: {:noreply, load(socket)}

  def handle_event("save", %{"name" => name, "value" => value}, socket) do
    secret = Enum.find(socket.assigns.missing, &(&1.name == name))

    input = %{
      "owner" => @owner,
      "name" => secret.name,
      "purpose" => secret.purpose,
      "value" => String.trim(value)
    }

    case Wardrik.run(socket.assigns.scope, "secrets.put", input) do
      {:ok, nil} ->
        {:noreply,
         socket
         |> remember_restart(secret)
         |> put_flash(:info, "Saved #{name}.")
         |> load()}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, error.message)}
    end
  end

  defp remember_restart(socket, secret) do
    if RequiredSecrets.read_at_start?(secret),
      do: update(socket, :restart, &(&1 ++ [secret.name])),
      else: socket
  end

  defp count(checks, status), do: Enum.count(checks, &(elem(&1, 0) == status))

  defp summarize(checks) do
    case {count(checks, :fail), count(checks, :warn)} do
      {0, 0} -> "Everything works"
      {0, warned} -> "#{Doctor.pluralize(warned, "warning")}, nothing failed"
      {failed, _warned} -> "#{Doctor.pluralize(failed, "check")} failed"
    end
  end

  defp pill(:ok), do: "ok"
  defp pill(:warn), do: "waiting"
  defp pill(:fail), do: "failed"

  defp label(:ok), do: "ok"
  defp label(:warn), do: "warning"
  defp label(:fail), do: "failed"

  @impl true
  def render(assigns) do
    ~H"""
    <.head
      title="Health"
      lead="Checks this deployment's settings, secrets, storage and the services it connects to."
    >
      <:actions>
        <button :if={!@error} class="btn" phx-click="check" disabled={@checks == nil}>
          {if @checks, do: "Check again", else: "Checking…"}
        </button>
      </:actions>
    </.head>
    <div :if={@error} class="flash error" role="alert">{@error}</div>

    <div :if={@restart != []} class="flash info" role="status">
      The daemon reads the secrets in config.yaml as it starts. Restart it to use {Enum.join(@restart, ", ")}.
    </div>

    <div :if={@missing != []} class="card" id="missing-secrets">
      <header>Missing secrets</header>
      <form :for={secret <- @missing} id={"secret-#{secret.name}"} class="body" phx-submit="save">
        <input type="hidden" name="name" value={secret.name} />
        <div class="field">
          <label for={"value-#{secret.name}"}><code>{secret.name}</code></label>
          <div class="move" style="margin-top: 0">
            <input
              id={"value-#{secret.name}"}
              type="password"
              name="value"
              required
              autocomplete="off"
            />
            <button class="btn primary" phx-disable-with="Saving…">Save</button>
          </div>
          <div class="hint">
            {secret.ask} Needed by {Enum.join(secret.uses, "; ")}.
            <a :if={secret.link} href={secret.link} target="_blank" rel="noopener">Get one</a>
          </div>
        </div>
      </form>
    </div>

    <div :if={!@error} class="card" aria-busy={to_string(@checks == nil)}>
      <header>{if @checks, do: summarize(@checks), else: "Checking…"}</header>
      <table :if={@checks} class="list stack">
        <thead><tr><th>Status</th><th>Check</th><th>Found</th></tr></thead>
        <tbody>
          <tr :for={{status, name, found} <- @checks}>
            <td class="lead"><span class={["pill", pill(status)]}>{label(status)}</span></td>
            <td data-label="Check"><code>{name}</code></td>
            <td data-label="Found">{found}</td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end
end
