defmodule WardrikWeb.PoliciesLive do
  @moduledoc false
  use Phoenix.LiveView

  import WardrikWeb.Components

  alias Phoenix.LiveView.JS
  alias WardrikWeb.Owners
  alias WardrikWeb.PageChat
  alias WardrikWeb.SettingPage

  @order ~w(allow ask deny default budget judge)
  @blank "allow: []\nask: {}\ndeny: []\n"

  @impl true
  def mount(_params, _session, socket) do
    page = SettingPage.fetch!(:policies)
    source = socket.assigns.dashboard.settings[:policies]

    socket =
      socket
      |> assign(
        page: page,
        page_title: page.label,
        source: source,
        owners: list_owners(source, socket.assigns.scope),
        owner: nil,
        counts: %{},
        policies: [],
        policy: nil,
        name: "",
        yaml: "",
        edited: nil,
        problem: nil,
        error: nil
      )
      |> PageChat.attach(&describe_chat/1)

    {:ok, socket}
  end

  defp list_owners(nil, _scope), do: []
  defp list_owners({module, opts}, scope), do: module.owners(scope, opts)

  @impl true
  def handle_params(_params, _uri, %{assigns: %{source: nil}} = socket), do: {:noreply, socket}

  def handle_params(params, _uri, socket) do
    owner = params["owner"] || List.first(socket.assigns.owners)

    socket
    |> assign(:owner, owner)
    |> load()
    |> choose(params)
    |> then(&{:noreply, &1})
  end

  defp load(%{assigns: %{scope: scope, owner: owner, owners: owners}} = socket) do
    counts = Owners.count(owners, &list_shown(scope, &1))

    case list_shown(scope, owner) do
      {:ok, policies} -> assign(socket, policies: policies, counts: counts, error: nil)
      {:error, error} -> assign(socket, policies: [], counts: counts, error: message(error))
    end
  end

  defp list_shown(scope, owner) do
    with {:ok, %{"policies" => own}} <- list(scope, owner),
         {:ok, declared} <- list_declared(scope, owner),
         do: {:ok, declared ++ own}
  end

  defp list(scope, owner), do: Wardrik.Scope.run(scope, "policies.list", %{"owner" => owner})

  defp list_declared(_scope, "deployment"), do: {:ok, []}

  defp list_declared(scope, _owner) do
    with {:ok, %{"policies" => policies}} <- list(scope, "deployment"),
         do: {:ok, Enum.filter(policies, &(&1["source"] == "config"))}
  end

  defp choose(socket, %{"new" => _new}) do
    socket
    |> assign(policy: nil, name: "", yaml: @blank)
    |> check()
  end

  defp choose(%{assigns: %{policies: policies}} = socket, %{"policy" => name}) do
    case Enum.find(policies, &(&1["name"] == name)) do
      nil -> assign(socket, policy: nil, yaml: "", edited: nil, problem: nil)
      policy -> check(open(socket, policy))
    end
  end

  defp choose(socket, _params), do: assign(socket, policy: nil, yaml: "", edited: nil)

  defp open(socket, %{"source" => "config", "name" => name} = policy),
    do: assign(socket, policy: policy, name: name <> "-2", yaml: write_yaml(policy["policy"]))

  defp open(socket, %{"name" => name} = policy),
    do: assign(socket, policy: policy, name: name, yaml: write_yaml(policy["policy"]))

  defp write_yaml(rules) do
    known = Enum.filter(@order, &Map.has_key?(rules, &1))
    other = Enum.sort(Map.keys(rules) -- @order)

    (known ++ other)
    |> Enum.map_join(&Ymlr.document!(%{&1 => rules[&1]}))
    |> String.replace("---\n", "")
  end

  @impl true
  def handle_event("owner", %{"owner" => owner}, socket),
    do: {:noreply, push_patch(socket, to: path(socket.assigns, %{"owner" => owner}))}

  def handle_event("edit", params, socket), do: {:noreply, change(socket, params)}

  def handle_event("save", params, socket) do
    socket
    |> change(params)
    |> save()
    |> then(&{:noreply, &1})
  end

  def handle_event("remove", _params, %{assigns: %{policy: %{"name" => name}}} = socket) do
    %{scope: scope, owner: owner} = socket.assigns
    input = %{"owner" => owner, "name" => name}

    case Wardrik.Scope.run(scope, "policies.remove", input) do
      {:ok, _removed} ->
        {:noreply,
         socket
         |> put_flash(:info, "Removed #{name}.")
         |> push_patch(to: path(socket.assigns, %{"owner" => owner}))}

      {:error, error} ->
        {:noreply, assign(socket, :problem, message(error))}
    end
  end

  defp change(socket, %{"yaml" => yaml, "name" => name}) do
    socket
    |> assign(yaml: yaml, name: String.trim(name))
    |> check()
  end

  defp save(%{assigns: %{edited: nil}} = socket), do: socket

  defp save(%{assigns: %{scope: scope, owner: owner, name: name, edited: edited}} = socket) do
    input = %{"owner" => owner, "name" => name, "policy" => edited}

    case Wardrik.Scope.run(scope, "policies.put", input) do
      {:ok, _saved} ->
        socket
        |> put_flash(:info, "Saved #{name}. Agents that use it apply it from their next turn.")
        |> push_patch(to: path(socket.assigns, %{"owner" => owner, "policy" => name}))

      {:error, error} ->
        assign(socket, :problem, message(error))
    end
  end

  defp check(%{assigns: %{yaml: yaml}} = socket) do
    case read_yaml(yaml) do
      {:ok, rules} ->
        socket
        |> mark(%{})
        |> assign(:edited, rules)
        |> ask_check(rules)

      {:error, problem, at} ->
        socket
        |> mark(at)
        |> assign(edited: nil, problem: problem)
    end
  end

  defp read_yaml(yaml) do
    case YamlElixir.read_from_string(yaml) do
      {:ok, rules} when is_map(rules) ->
        {:ok, rules}

      {:ok, nil} ->
        {:ok, %{}}

      {:ok, _other} ->
        {:error, "A policy is a set of rules, such as allow: [web_search].", %{}}

      {:error, %{line: line, column: column}} when is_integer(line) ->
        {:error,
         "This isn't valid YAML at line #{line}, column #{column}. Check the indentation and brackets.",
         %{line: line, column: column}}

      {:error, _error} ->
        {:error, "This isn't valid YAML. Check the indentation and brackets.", %{}}
    end
  end

  defp mark(socket, at), do: push_event(socket, "yaml-problem", at)

  defp ask_check(%{assigns: %{name: ""}} = socket, _rules),
    do: assign(socket, :problem, "Give the policy a name.")

  defp ask_check(%{assigns: %{scope: scope, owner: owner, name: name}} = socket, rules) do
    input = %{"owner" => owner, "name" => name, "policy" => rules}

    case Wardrik.Scope.run(scope, "policies.check", input) do
      {:ok, %{"valid" => true}} -> assign(socket, :problem, nil)
      {:ok, %{"problem" => problem}} -> assign(socket, :problem, problem)
      {:error, error} -> assign(socket, :problem, message(error))
    end
  end

  defp path(%{dashboard: dashboard, page: page}, params),
    do: WardrikWeb.path(dashboard, [page.path], params)

  defp from(%{"source" => "config"}), do: "config"
  defp from(_saved), do: "saved"

  defp say_save(%{"source" => "runtime", "name" => name}, name), do: "Save"
  defp say_save(_policy, name), do: "Save as #{name}"

  defp describe_chat(socket) do
    %{page: page, owner: owner, policies: policies, policy: policy} = socket.assigns

    [
      PageChat.describe_page(page),
      describe_owner(owner),
      describe_policies(policies),
      describe_policy(policy)
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
  end

  defp describe_owner(nil), do: nil
  defp describe_owner(owner), do: "The page shows the #{owner} owner's policies."

  defp describe_policies([]), do: "The page lists no policies."

  defp describe_policies(policies) do
    names = Enum.map_join(policies, ", ", & &1["name"])
    "The page lists these policies: #{names}."
  end

  defp describe_policy(nil), do: nil
  defp describe_policy(policy), do: "The person has the policy #{policy["name"]} open."

  @impl true
  def render(%{source: nil} = assigns) do
    ~H"""
    <.head title={@page.label} lead={@page.lead} />
    <.off key={@page.key} behaviour={@page.behaviour} />
    """
  end

  def render(assigns) do
    ~H"""
    <.head title={@page.label} lead={@page.lead}>
      <:actions>
        <.link
          class="btn"
          patch={path(%{dashboard: @dashboard, page: @page}, %{"owner" => @owner, "new" => "1"})}
        >
          New policy
        </.link>
      </:actions>
    </.head>
    <.owner_picker owners={@owners} owner={@owner} counts={@counts} person={@scope.principal.id} />
    <div :if={@error} class="flash error" role="alert">{@error}</div>

    <div :if={!@error} class="policies">
      <div class="card">
        <nav class="policy-list" aria-label="Policies">
          <.link
            :for={policy <- @policies}
            class={[@policy && @policy["name"] == policy["name"] && "on"]}
            patch={
              path(%{dashboard: @dashboard, page: @page}, %{
                "owner" => @owner,
                "policy" => policy["name"]
              })
            }
          >
            <code>{policy["name"]}</code>
            <span class="sub">{from(policy)}</span>
            <span :if={policy["agents"] != []} class="sub">
              Used by {Enum.map_join(policy["agents"], ", ", & &1["name"])}
            </span>
          </.link>
        </nav>
        <div :if={@policies == []} class="empty">No policies for {@owner}.</div>
      </div>

      <div class="policy-main">
        <div :if={!@policy && @yaml == ""} class="card">
          <div class="empty">Choose a policy to read or edit it, or start a new one.</div>
        </div>

        <form
          :if={@policy || @yaml != ""}
          id="policy-form"
          class="card"
          phx-change="edit"
          phx-submit="save"
        >
          <header>
            <span :if={@policy}><code>{@policy["name"]}</code></span>
            <span :if={!@policy}>New policy</span>
            <span :if={@policy && @policy["source"] == "config"} class="sub">
              from the deployment's configuration. Edit it here, then save it under a new name.
            </span>
          </header>
          <div class="body">
            <div
              id={"policy-editor-" <> ((@policy && @policy["name"]) || "new")}
              class="editor"
              phx-hook="YamlEditor"
              phx-update="ignore"
            >
              <pre class="code" aria-hidden="true"><code class="language-yaml">{@yaml}</code></pre>
              <textarea
                name="yaml"
                spellcheck="false"
                phx-debounce="300"
                aria-label="Policy"
                phx-mounted={JS.ignore_attributes(["style"])}
              >{@yaml}</textarea>
            </div>
            <p :if={@problem} class="problem" role="alert">{@problem}</p>
            <p :if={!@problem} class="sub">
              The policy is valid. See the
              <a href="https://wardrik.tech/reference/policies/" target="_blank" rel="noopener">policy reference</a>
              for every rule.
            </p>
            <div class="actions">
              <label class="check" for="policy-name">Name</label>
              <input id="policy-name" type="text" name="name" value={@name} phx-debounce="300" />
              <button class="btn primary" type="submit" disabled={@problem != nil}>
                {say_save(@policy, @name)}
              </button>
              <button
                :if={@policy && @policy["source"] == "runtime"}
                class="btn danger"
                type="button"
                phx-click="remove"
                data-confirm={"Remove #{@policy["name"]}?"}
              >
                Remove
              </button>
            </div>
            <div :if={@policy && @policy["agents"] != []} class="sub users">
              Used by
              <.link
                :for={agent <- @policy["agents"]}
                navigate={WardrikWeb.path(@dashboard, ["agents", agent["id"]])}
              >
                {agent["name"]}
              </.link>
            </div>
          </div>
        </form>
        <.panels
          :if={@policy || @yaml != ""}
          dashboard={@dashboard}
          slot={:policy}
          scope={@scope}
          assigns={%{policy: @policy, name: @name, edited: @edited}}
        />
      </div>
    </div>

    <PageChat.toggle chat={@chat} open={@chat_open} />
    <PageChat.drawer
      chat={@chat}
      open={@chat_open}
      items={@streams.items}
      more={@more}
      shown={@shown}
      working={@chat_working}
      prompts={Map.get(@page.prompts, :any, [])}
    />
    """
  end
end
