defmodule WardrikDaemon.Web.EnvImport do
  @moduledoc false

  # Saves the variables of a pasted .env file as secrets. The page lists their names, and never
  # sends their values back to the browser.

  use Phoenix.LiveComponent

  import WardrikWeb.Components

  alias WardrikDaemon.EnvFile
  alias WardrikDaemon.RequiredSecrets

  @purposes WardrikProtocol.schema("secret_input")["properties"]["purpose"]["enum"]

  @impl true
  def mount(socket) do
    socket = assign(socket, :purposes, @purposes)
    {:ok, clear(socket)}
  end

  @impl true
  def update(%{owner: owner} = assigns, socket) do
    moved? = Map.get(socket.assigns, :owner, owner) != owner
    socket = assign(socket, assigns)
    {:ok, if(moved?, do: clear(socket), else: socket)}
  end

  defp clear(socket), do: assign(socket, variables: %{}, rows: [], problem: nil)

  @impl true
  def handle_event("read", %{"text" => text}, socket) do
    variables =
      text
      |> EnvFile.parse()
      |> Map.reject(fn {_name, value} -> value == "" end)

    if variables == %{},
      do:
        {:noreply, assign(socket, :problem, "That sets no variables. Write each as NAME=value.")},
      else: {:noreply, choose(socket, variables)}
  end

  def handle_event("change", params, socket), do: {:noreply, update_rows(socket, params)}

  def handle_event("all", _params, socket),
    do: {:noreply, update(socket, :rows, fn rows -> Enum.map(rows, &%{&1 | chosen?: true}) end)}

  def handle_event("cancel", _params, socket), do: {:noreply, clear(socket)}

  def handle_event("save", params, socket) do
    socket = update_rows(socket, params)

    case Enum.filter(socket.assigns.rows, & &1.chosen?) do
      [] -> {:noreply, assign(socket, :problem, "Choose the variables to save.")}
      chosen -> {:noreply, save(socket, chosen)}
    end
  end

  defp choose(socket, variables) do
    needed =
      socket.endpoint.config(:daemon).dirs
      |> RequiredSecrets.list()
      |> Map.new(&{&1.name, &1})

    saved = list_saved(socket)

    rows =
      variables
      |> Map.keys()
      |> Enum.sort()
      |> Enum.map(&build_row(&1, needed[&1], &1 in saved))

    assign(socket, variables: variables, rows: rows, problem: nil)
  end

  defp build_row(name, nil, saved?),
    do: %{
      name: name,
      purpose: "api_key",
      uses: [],
      at_start?: false,
      chosen?: false,
      saved?: saved?
    }

  defp build_row(name, secret, saved?) do
    %{
      name: name,
      purpose: secret.purpose,
      uses: secret.uses,
      at_start?: RequiredSecrets.read_at_start?(secret),
      chosen?: true,
      saved?: saved?
    }
  end

  defp list_saved(socket) do
    input = %{"owner" => socket.assigns.owner}

    case Wardrik.run(socket.assigns.scope, "secrets.list", input) do
      {:ok, %{"secrets" => secrets}} -> Enum.map(secrets, & &1["name"])
      {:error, _hidden} -> []
    end
  end

  defp update_rows(socket, params) do
    chosen = List.wrap(params["chosen"])
    purposes = params["purpose"] || %{}

    update(socket, :rows, fn rows ->
      Enum.map(rows, &%{&1 | chosen?: &1.name in chosen, purpose: purposes[&1.name]})
    end)
  end

  defp save(socket, chosen) do
    case Enum.reduce_while(chosen, [], &seal(socket, &1, &2)) do
      {:error, problem} ->
        assign(socket, :problem, problem)

      rows ->
        names =
          rows
          |> Enum.reverse()
          |> Enum.map_join(", ", & &1.name)

        socket
        |> clear()
        |> flash(:info, "Saved #{names}." <> say_restart(rows))
        |> push_patch(to: secrets_path(socket))
    end
  end

  defp seal(%{assigns: %{scope: scope, owner: owner, variables: variables}}, row, sealed) do
    input = %{
      "owner" => owner,
      "name" => row.name,
      "purpose" => row.purpose,
      "value" => variables[row.name]
    }

    case Wardrik.run(scope, "secrets.put", input) do
      {:ok, nil} -> {:cont, [row | sealed]}
      {:error, error} -> {:halt, {:error, "#{row.name} wasn't saved: #{error.message}"}}
    end
  end

  defp say_restart(rows) do
    if Enum.any?(rows, & &1.at_start?),
      do: " The daemon reads the secrets in config.yaml as it starts, so restart it to use them.",
      else: ""
  end

  defp secrets_path(%{assigns: %{dashboard: dashboard, owner: owner}}),
    do: WardrikWeb.path(dashboard, ["secrets"], %{"owner" => owner})

  @impl true
  def render(assigns) do
    ~H"""
    <div class="card" id="env-import">
      <header>Import an .env file</header>
      <div class="body">
        <div :if={@problem} class="flash error" role="alert">{@problem}</div>

        <form :if={@rows == []} id="env-paste" phx-submit="read" phx-target={@myself}>
          <div class="field">
            <label for="env-text">Paste the file's text</label>
            <textarea
              id="env-text"
              name="text"
              rows="5"
              required
              autocomplete="off"
              spellcheck="false"
              placeholder="ANTHROPIC_API_KEY=sk-…"
            ></textarea>
            <div class="hint">Nothing is saved until you choose which variables to keep.</div>
          </div>
          <button class="btn primary">Continue</button>
        </form>

        <form
          :if={@rows != []}
          id="env-choose"
          phx-change="change"
          phx-submit="save"
          phx-target={@myself}
        >
          <p class="sub" style="margin-top: 0">
            Choose what to save for {@owner}. The ones this deployment needs are already chosen.
          </p>
          <table class="list stack">
            <thead><tr><th>Name</th><th>Purpose</th><th></th></tr></thead>
            <tbody>
              <tr :for={row <- @rows}>
                <td class="lead">
                  <label class="check">
                    <input type="checkbox" name="chosen[]" value={row.name} checked={row.chosen?} />
                    <code>{row.name}</code>
                  </label>
                </td>
                <td data-label="Purpose">
                  <select name={"purpose[#{row.name}]"} aria-label={"Purpose of #{row.name}"}>
                    <option :for={purpose <- @purposes} value={purpose} selected={purpose == row.purpose}>
                      {purpose}
                    </option>
                  </select>
                </td>
                <td class="sub">
                  <div :if={row.uses != []}>Needed by {Enum.join(row.uses, "; ")}</div>
                  <div :if={row.saved?}>Replaces the saved one</div>
                </td>
              </tr>
            </tbody>
          </table>
          <div class="actions" style="margin-top: 12px">
            <button class="btn primary" phx-disable-with="Saving…">Save the chosen</button>
            <button type="button" class="btn" phx-click="all" phx-target={@myself}>Choose all</button>
            <button type="button" class="btn" phx-click="cancel" phx-target={@myself}>Cancel</button>
          </div>
        </form>
      </div>
    </div>
    """
  end
end
