defmodule WardrikWeb.HealthLive do
  @moduledoc false
  use Phoenix.LiveView

  import WardrikWeb.Components

  alias WardrikWeb.Deployment
  alias WardrikWeb.PageChat

  @order %{"fail" => 0, "warn" => 1, "ok" => 2}

  @prompts [
    "Why did a check fail, and how do I fix it?",
    "What should I fix first?"
  ]

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(page_title: "Health", checks: nil, missing: [], restart: [], error: nil)
      |> PageChat.attach(&describe_chat/1)

    {:ok, if(connected?(socket), do: check(socket), else: socket)}
  end

  # A check can wait on a service that doesn't answer.
  defp check(%{assigns: %{dashboard: dashboard, scope: scope}} = socket) do
    socket
    |> assign(:checks, nil)
    |> start_async(:checks, fn -> Deployment.run(dashboard, scope, "health.check", %{}) end)
  end

  @impl true
  def handle_async(:checks, {:ok, {:ok, %{"checks" => checks, "missing" => missing}}}, socket) do
    checks = Enum.sort_by(checks, &@order[&1["status"]])
    {:noreply, assign(socket, checks: checks, missing: missing)}
  end

  def handle_async(:checks, {:ok, {:error, error}}, socket),
    do: {:noreply, assign(socket, error: error.message)}

  def handle_async(:checks, {:exit, _reason}, socket),
    do:
      {:noreply,
       socket
       |> assign(:checks, [])
       |> put_flash(:error, "The checks stopped before they finished. Run them again.")}

  @impl true
  def handle_event("check", _params, socket), do: {:noreply, check(socket)}

  def handle_event("save", %{"name" => name, "value" => value}, socket) do
    secret = Enum.find(socket.assigns.missing, &(&1["name"] == name))

    input = %{
      "owner" => "deployment",
      "name" => name,
      "purpose" => secret["purpose"],
      "value" => String.trim(value)
    }

    case Wardrik.Scope.run(socket.assigns.scope, "secrets.put", input) do
      {:ok, nil} ->
        {:noreply,
         socket
         |> remember_restart(secret)
         |> update(:missing, &List.delete(&1, secret))
         |> put_flash(:info, "Saved #{name}.")
         |> check()}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, error.message)}
    end
  end

  defp remember_restart(socket, %{"restart" => true, "name" => name}),
    do: update(socket, :restart, &(&1 ++ [name]))

  defp remember_restart(socket, _secret), do: socket

  defp count(checks, status), do: Enum.count(checks, &(&1["status"] == status))

  defp summarize(checks) do
    case {count(checks, "fail"), count(checks, "warn")} do
      {0, 0} -> "Everything works"
      {0, warned} -> "#{pluralize(warned, "warning")}, nothing failed"
      {failed, _warned} -> "#{pluralize(failed, "check")} failed"
    end
  end

  defp pluralize(1, thing), do: "1 #{thing}"
  defp pluralize(count, thing), do: "#{count} #{thing}s"

  defp describe_chat(%{assigns: assigns}) do
    [
      "The person is writing from the dashboard's Health page. It checks this deployment's settings, secrets, storage and the services it connects to.",
      describe_checks(assigns.error, assigns.checks),
      describe_missing(assigns.missing)
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
  end

  defp describe_checks(nil, nil), do: "The checks are still running."

  defp describe_checks(nil, checks) do
    checks
    |> Enum.map(&describe_check/1)
    |> PageChat.describe_list("The checks found:")
  end

  defp describe_checks(error, _checks), do: "The checks couldn't run: #{error}"

  defp describe_check(check),
    do: "- #{check["name"]}: #{label(check["status"])}. #{check["found"]}"

  defp describe_missing([]), do: nil

  defp describe_missing(missing) do
    missing
    |> Enum.map(&describe_secret/1)
    |> PageChat.describe_list("These secrets are missing:")
  end

  defp describe_secret(secret),
    do: "- #{secret["name"]}: #{secret["ask"]} Needed by #{Enum.join(secret["uses"], "; ")}."

  defp pill("ok"), do: "ok"
  defp pill("warn"), do: "waiting"
  defp pill("fail"), do: "failed"

  defp label("ok"), do: "ok"
  defp label("warn"), do: "warning"
  defp label("fail"), do: "failed"

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :prompts, @prompts)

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
      The deployment reads the secrets in config.yaml as it starts. Restart it to use {Enum.join(
        @restart,
        ", "
      )}.
    </div>

    <div :if={@missing != []} class="card" id="missing-secrets">
      <header>Missing secrets</header>
      <form :for={secret <- @missing} id={"secret-#{secret["name"]}"} class="body" phx-submit="save">
        <input type="hidden" name="name" value={secret["name"]} />
        <div class="field">
          <label for={"value-#{secret["name"]}"}><code>{secret["name"]}</code></label>
          <div class="move" style="margin-top: 0">
            <input
              id={"value-#{secret["name"]}"}
              type="password"
              name="value"
              required
              autocomplete="off"
            />
            <button class="btn primary" phx-disable-with="Saving…">Save</button>
          </div>
          <div class="hint">
            {secret["ask"]} Needed by {Enum.join(secret["uses"], "; ")}.
            <a :if={secret["link"]} href={secret["link"]} target="_blank" rel="noopener">Get one</a>
          </div>
        </div>
      </form>
    </div>

    <div :if={!@error} class="card" aria-busy={to_string(@checks == nil)}>
      <header>{if @checks, do: summarize(@checks), else: "Checking…"}</header>
      <table :if={@checks} class="list stack">
        <thead>
          <tr>
            <th>Status</th><th>Check</th><th>Found</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={check <- @checks}>
            <td class="lead">
              <span class={["pill", pill(check["status"])]}>{label(check["status"])}</span>
            </td>
            <td data-label="Check"><code>{check["name"]}</code></td>
            <td data-label="Found">{check["found"]}</td>
          </tr>
        </tbody>
      </table>
    </div>

    <PageChat.toggle chat={@chat} open={@chat_open} />
    <PageChat.drawer
      timezone={@timezone}
      chat={@chat}
      open={@chat_open}
      items={@streams.items}
      more={@more}
      shown={@shown}
      working={@chat_working}
      links={PageChat.list_links(@dashboard, @input)}
      prompts={@prompts}
      hint="The assistant sees these checks. Ask it why one failed or what to do next."
    />
    """
  end
end
