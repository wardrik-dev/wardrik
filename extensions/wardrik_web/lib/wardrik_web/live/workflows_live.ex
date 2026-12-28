defmodule WardrikWeb.WorkflowsLive do
  @moduledoc false
  use Phoenix.LiveView

  import WardrikWeb.Components
  import WardrikWeb.SectionCard

  alias Phoenix.LiveView.JS
  alias WardrikWeb.Follow
  alias WardrikWeb.Owners
  alias WardrikWeb.PageChat
  alias WardrikWeb.RunFeed
  alias WardrikWeb.RunGraph
  alias WardrikWeb.RunStats
  alias WardrikWeb.SecretChecks
  alias WardrikWeb.SettingPage
  alias WardrikWeb.Timeline
  alias WardrikWeb.WorkflowYaml
  alias WardrikWeb.YamlForm

  @tool "workflows_put"
  @retry 5_000
  @tick 1_000
  @log_shown 2_000
  @yaml_shown 8_000
  @blank """
  on:
    workflow_dispatch:
      inputs:
        topic: {required: true}
  jobs:
    draft:
      steps:
        - id: write
          agent: assistant
          prompt: Write a short note about ${{ inputs.topic }}.
  """
  @primer "A workflow file has `on`, `env` and `jobs`. `on.workflow_dispatch.inputs` declares " <>
            "the run's inputs. Each job has `steps`, and can have `needs`, `if`, `runs-on` (the " <>
            "runner that its `run:` steps need), `env`, `outputs`, `strategy.matrix`, and " <>
            "`send-back` (`to`, `if`, `feedback`, `max-iterations`), which sends the job's work back " <>
            "to an earlier job. A step runs a command with `run:`, or asks an agent with `agent:` " <>
            "and `prompt:`. A step's `outputs` are JSON Schemas that the agent fills in. " <>
            "Expressions in `${{ }}` read `inputs`, `needs`, `steps`, `matrix`, `sent_back`, `env` " <>
            "and `secrets`."

  @impl true
  def mount(_params, _session, socket) do
    page = SettingPage.fetch!(:workflows)
    source = socket.assigns.dashboard.settings[:workflows]

    socket =
      socket
      |> assign(
        page: page,
        page_title: page.label,
        source: source,
        owners: list_owners(source, socket.assigns.scope),
        base_url: read_base_url(source, socket.assigns.scope),
        names: Owners.read_names(socket.assigns.dashboard, socket.assigns.scope),
        owner: nil,
        sections: [],
        problems: [],
        workflows: [],
        workflow: nil,
        name: "",
        yaml: "",
        revision: 0,
        edited: nil,
        problem: nil,
        runs: [],
        stats: nil,
        secrets: [],
        run: nil,
        feed: nil,
        ticking: false,
        job: nil,
        now: nil,
        call: nil
      )
      |> PageChat.init()

    {:ok, socket}
  end

  defp list_owners(nil, _scope), do: []
  defp list_owners({module, opts}, scope), do: module.owners(scope, opts)

  defp read_base_url(nil, _scope), do: ""
  defp read_base_url({module, opts}, scope), do: module.base_url(scope, opts)

  @impl true
  def handle_params(_params, _uri, %{assigns: %{source: nil}} = socket), do: {:noreply, socket}

  def handle_params(params, _uri, socket) do
    %{owners: owners, scope: scope} = socket.assigns
    owner = params["owner"] || Owners.choose_owner(owners, scope.principal.id)

    socket
    |> assign(:owner, owner)
    |> load()
    |> choose(params)
    |> open_run(params["run"])
    |> then(&{:noreply, &1})
  end

  defp load(%{assigns: %{scope: scope, owner: owner, owners: owners, names: names}} = socket) do
    {sections, problems} =
      Owners.group(owners, &list(scope, &1), person: scope.principal.id, names: names)

    assign(socket,
      sections: sections,
      problems: problems,
      workflows: Owners.find_items(sections, owner)
    )
  end

  defp list(scope, owner) do
    with {:ok, %{"workflows" => workflows}} <-
           Wardrik.Scope.run(scope, "workflows.list", %{"owner" => owner}),
         do: {:ok, Enum.map(workflows, &read_workflow/1)}
  end

  defp read_workflow(workflow), do: Map.put_new(workflow, "jobs", [])

  defp choose(socket, %{"new" => _new}) do
    socket
    |> assign(workflow: nil, name: "", runs: [], stats: nil)
    |> replace_yaml(@blank)
  end

  defp choose(%{assigns: %{workflows: workflows}} = socket, %{"workflow" => name}) do
    case Enum.find(workflows, &(&1["name"] == name)) do
      nil ->
        assign(socket, workflow: nil, yaml: "", edited: nil, problem: nil, runs: [], stats: nil)

      workflow ->
        open_listed(socket, workflow)
    end
  end

  defp choose(socket, _params),
    do: assign(socket, workflow: nil, yaml: "", edited: nil, runs: [], stats: nil)

  defp open(socket, %{"source" => "config", "name" => name} = workflow) do
    socket
    |> assign(workflow: workflow, name: name <> "-2")
    |> replace_yaml(write_workflow(workflow["workflow"]))
  end

  defp open(socket, %{"name" => name} = workflow) do
    socket
    |> assign(workflow: workflow, name: name)
    |> replace_yaml(write_workflow(workflow["workflow"]))
  end

  defp replace_yaml(socket, yaml) do
    socket
    |> assign(yaml: yaml, revision: socket.assigns.revision + 1)
    |> check()
  end

  defp write_workflow(fields) do
    fields
    |> Map.delete("name")
    |> WorkflowYaml.write()
  end

  defp load_runs(%{assigns: %{workflow: %{"owner" => owner, "name" => name}}} = socket) do
    scope = socket.assigns.scope
    workflow = %{"owner" => owner, "name" => name}
    limited = Map.put(workflow, "limit", 10)
    listed = Wardrik.Scope.run(scope, "workflow_runs.list", limited)
    counted = Wardrik.Scope.run(scope, "workflow_runs.stats", workflow)

    socket
    |> assign(runs: take_runs(listed), now: DateTime.utc_now())
    |> assign(:stats, take_stats(counted))
  end

  defp load_runs(socket), do: assign(socket, runs: [], stats: nil)

  defp take_runs({:ok, %{"runs" => runs}}), do: Enum.map(runs, &read_run/1)
  defp take_runs({:error, _error}), do: []

  defp take_stats({:ok, %{"runs" => runs} = stats}) when runs > 0, do: stats
  defp take_stats(_none), do: nil

  defp open_run(socket, nil) do
    socket
    |> assign(:run, nil)
    |> follow_run()
  end

  defp open_run(%{assigns: %{scope: scope, workflow: workflow}} = socket, id) do
    owner = (workflow && workflow["owner"]) || socket.assigns.owner

    case Wardrik.Scope.run(scope, "workflow_runs.get", %{"owner" => owner, "run" => id}) do
      {:ok, run} -> show_run(socket, run)
      {:error, error} -> fail_run(socket, error)
    end
  end

  defp read_run(%{"id" => id} = run), do: Map.put_new(run, "title", id)

  defp show_run(socket, run) do
    run = read_run(run)

    socket
    |> assign(run: run, now: DateTime.utc_now())
    |> assign(:job, choose_job(socket.assigns[:job], run["jobs"]))
    |> follow_run()
    |> tick()
  end

  defp tick(%{assigns: %{run: %{"status" => "running"}, ticking: false}} = socket) do
    if connected?(socket), do: Process.send_after(self(), :tick, @tick)
    assign(socket, :ticking, connected?(socket))
  end

  defp tick(socket), do: socket

  defp choose_job(open, jobs) do
    if Enum.any?(jobs, &(&1["id"] == open)), do: open, else: RunGraph.choose(jobs)
  end

  defp refresh(socket, run) do
    socket
    |> load_runs()
    |> show_run(run)
  end

  defp fail_run(socket, error) do
    socket
    |> assign(:run, nil)
    |> put_flash(:error, message(error))
  end

  defp open_listed(socket, workflow) do
    socket
    |> open(workflow)
    |> load_runs()
    |> load_secrets()
  end

  defp load_secrets(%{assigns: %{workflow: %{"owner" => owner, "name" => name}}} = socket) do
    %{scope: scope, owners: owners} = socket.assigns
    assign(socket, :secrets, SecretChecks.check(scope, owner, name, owners))
  end

  defp follow_run(%{assigns: %{run: %{"id" => id}, feed: {id, _feed}}} = socket), do: socket

  defp follow_run(%{assigns: %{run: run, feed: feed}} = socket) do
    :ok = stop_feed(feed)

    if run && connected?(socket),
      do: assign(socket, :feed, {run["id"], start_feed(socket.assigns, run["id"])}),
      else: assign(socket, :feed, nil)
  end

  defp stop_feed(nil), do: :ok
  defp stop_feed({_id, feed}), do: RunFeed.stop(feed)

  defp start_feed(assigns, id) do
    owner = (assigns.workflow && assigns.workflow["owner"]) || assigns.owner
    RunFeed.start(assigns.scope, owner, id)
  end

  defp take_run(%{assigns: %{run: open}} = socket, run) do
    socket = show_run(socket, run)
    if open["status"] == run["status"], do: socket, else: load_runs(socket)
  end

  @impl true
  def handle_event("edit", params, socket), do: {:noreply, change(socket, params)}

  def handle_event("save", params, socket) do
    socket
    |> change(params)
    |> settle_call()
    |> then(&{:noreply, &1})
  end

  def handle_event("discard", _params, socket),
    do:
      {:noreply, deny_call(socket, "The person discarded the assistant's workflow on the page.")}

  def handle_event("remove", _params, socket), do: {:noreply, remove(socket)}
  def handle_event("job", %{"id" => id}, socket), do: {:noreply, assign(socket, :job, id)}
  def handle_event("run", params, socket), do: {:noreply, run(socket, params["inputs"] || %{})}

  def handle_event(event, _params, socket) when event in ~w(cancel rerun),
    do: {:noreply, act(socket, event)}

  def handle_event("chat-open", _params, socket), do: {:noreply, PageChat.open(socket)}
  def handle_event("chat-close", _params, socket), do: {:noreply, PageChat.close(socket)}

  def handle_event("chat-new", _params, socket) do
    socket
    |> assign(:call, nil)
    |> PageChat.start()
    |> then(&{:noreply, &1})
  end

  def handle_event(event, %{"content" => content}, socket) when event in ~w(ask chat-prompt),
    do: {:noreply, PageChat.ask(socket, content, describe_chat(socket))}

  def handle_event(event, params, socket) when event in ~w(approve deny older),
    do: {:noreply, Timeline.handle_event(event, params, socket)}

  defp settle_call(%{assigns: %{call: %{state: {:waiting, id}}} = assigns} = socket) do
    if same_as_call?(assigns) do
      Timeline.handle_event("approve", %{"interrupt" => id}, socket)
    else
      socket
      |> deny_call("The person changed the workflow on the page and saved their own version.")
      |> save()
    end
  end

  defp settle_call(socket), do: save(socket)

  defp deny_call(%{assigns: %{call: %{state: {:waiting, id}}}} = socket, reason) do
    "deny"
    |> Timeline.handle_event(%{"interrupt" => id, "reason" => reason}, socket)
    |> assign(:call, nil)
  end

  defp deny_call(socket, _reason), do: socket

  defp remove(%{assigns: %{workflow: %{"name" => name}, scope: scope, owner: owner}} = socket) do
    case Wardrik.Scope.run(scope, "workflows.remove", %{"owner" => owner, "name" => name}) do
      {:ok, _removed} ->
        socket
        |> put_flash(:info, "Removed #{name}. Its runs are kept.")
        |> push_patch(to: path(socket.assigns, %{"owner" => owner}))

      {:error, error} ->
        assign(socket, :problem, message(error))
    end
  end

  defp run(%{assigns: %{workflow: workflow, scope: scope}} = socket, given) do
    %{"owner" => owner, "name" => name} = workflow

    inputs =
      workflow
      |> declare_inputs()
      |> read_inputs(given)

    case Wardrik.Scope.run(scope, "workflows.run", %{
           "owner" => owner,
           "name" => name,
           "inputs" => inputs
         }) do
      {:ok, %{"id" => id}} ->
        push_patch(socket,
          to: path(socket.assigns, %{"owner" => owner, "workflow" => name, "run" => id})
        )

      {:error, error} ->
        put_flash(socket, :error, message(error))
    end
  end

  defp act(%{assigns: %{run: %{"id" => id, "owner" => owner}, scope: scope}} = socket, event) do
    case Wardrik.Scope.run(scope, "workflow_runs.#{event}", %{"owner" => owner, "run" => id}) do
      {:ok, run} -> refresh(socket, run)
      {:error, error} -> put_flash(socket, :error, message(error))
    end
  end

  @impl true
  def handle_info({RunFeed, {:lost, id}}, %{assigns: %{run: %{"id" => id}}} = socket) do
    Process.send_after(self(), {:reopen, id}, @retry)
    {:noreply, assign(socket, :feed, nil)}
  end

  def handle_info({RunFeed, %{"id" => id} = run}, %{assigns: %{run: %{"id" => id}}} = socket),
    do: {:noreply, take_run(socket, run)}

  def handle_info({RunFeed, _stale}, socket), do: {:noreply, socket}

  def handle_info({:reopen, id}, %{assigns: %{run: %{"id" => id}}} = socket),
    do: {:noreply, open_run(socket, id)}

  def handle_info({:reopen, _id}, socket), do: {:noreply, socket}

  def handle_info(:tick, socket) do
    socket
    |> assign(now: DateTime.utc_now(), ticking: false)
    |> tick()
    |> then(&{:noreply, &1})
  end

  def handle_info({Follow, _message} = message, socket) do
    reload = fn socket ->
      socket
      |> PageChat.reload(@tool)
      |> PageChat.show_call(&take_call/2)
    end

    put = fn change, socket ->
      change
      |> PageChat.put_change(socket, @tool)
      |> PageChat.show_call(&take_call/2)
    end

    {:noreply, Follow.handle(message, socket, reload, on_event: put)}
  end

  defp take_call(socket, call) do
    socket
    |> fill(call)
    |> assign(:call, call)
    |> open_saved(call.state)
  end

  defp fill(%{assigns: %{call: %{id: id}}} = socket, %{id: id}), do: socket

  defp fill(socket, %{arguments: arguments}) do
    socket
    |> switch_owner(arguments["owner"])
    |> assign(:name, arguments["name"] || "")
    |> replace_yaml(write_workflow(arguments["workflow"] || %{}))
  end

  defp switch_owner(%{assigns: %{owner: owner}} = socket, owner), do: socket

  defp switch_owner(socket, owner) do
    if owner in socket.assigns.owners do
      socket
      |> assign(:owner, owner)
      |> load()
    else
      socket
    end
  end

  defp open_saved(socket, :ok) do
    socket = load(socket)

    case Enum.find(socket.assigns.workflows, &(&1["name"] == socket.assigns.name)) do
      nil -> socket
      workflow -> open_listed(socket, workflow)
    end
  end

  defp open_saved(socket, _state), do: socket

  defp same_as_call?(%{call: %{arguments: arguments}, name: name, edited: edited}) do
    called = Map.delete(arguments["workflow"] || %{}, "name")
    name == arguments["name"] and edited == called
  end

  defp change(socket, params), do: YamlForm.change(socket, params, &check/1)

  defp save(%{assigns: %{edited: nil}} = socket), do: socket

  defp save(%{assigns: %{scope: scope, owner: owner, name: name, edited: edited}} = socket) do
    input = %{"owner" => owner, "name" => name, "workflow" => edited}

    case Wardrik.Scope.run(scope, "workflows.put", input) do
      {:ok, _saved} ->
        socket
        |> put_flash(:info, "Saved #{name}. New runs use this version.")
        |> push_patch(to: path(socket.assigns, %{"owner" => owner, "workflow" => name}))

      {:error, error} ->
        assign(socket, :problem, message(error))
    end
  end

  defp check(socket),
    do:
      YamlForm.check(
        socket,
        &ask_check/2,
        "A workflow is a map with jobs, such as jobs: {build: {steps: [...]}}."
      )

  defp ask_check(%{assigns: %{name: ""}} = socket, _fields),
    do: assign(socket, :problem, "Give the workflow a name.")

  defp ask_check(%{assigns: %{scope: scope, owner: owner, name: name}} = socket, fields) do
    input = %{"owner" => owner, "name" => name, "workflow" => fields}

    case Wardrik.Scope.run(scope, "workflows.check", input) do
      {:ok, %{"valid" => true}} -> assign(socket, :problem, nil)
      {:ok, %{"problem" => problem}} -> assign(socket, :problem, problem)
      {:error, error} -> assign(socket, :problem, message(error))
    end
  end

  defp declare_inputs(%{"workflow" => fields}),
    do: get_in(fields, ["on", "workflow_dispatch", "inputs"]) || %{}

  defp read_inputs(declared, given) do
    for {name, fields} <- declared,
        Map.has_key?(given, name) or fields["type"] == "boolean",
        into: %{},
        do: {name, read_input(fields["type"], given[name])}
  end

  defp read_input("boolean", value), do: value == "true"

  defp read_input("number", value) do
    case Float.parse(value) do
      {number, ""} -> if number == trunc(number), do: trunc(number), else: number
      _other -> value
    end
  end

  defp read_input(_type, value), do: value

  defp path(%{dashboard: dashboard, page: page}, params),
    do: WardrikWeb.path(dashboard, [page.path], params)

  defp name_pill("success"), do: "ok"
  defp name_pill("failure"), do: "failed"
  defp name_pill("skipped"), do: "asleep"
  defp name_pill(status), do: status

  defp describe_chat(socket) do
    assigns = socket.assigns

    [
      PageChat.describe_page(assigns.page),
      describe_owner(assigns.owner),
      describe_workflows(assigns.sections),
      describe_open(assigns),
      describe_run(assigns.run),
      describe_tool(assigns.owner),
      @primer
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
  end

  defp describe_owner(nil), do: nil

  defp describe_owner(owner),
    do:
      "The page lists every owner's workflows. The open or new workflow is the #{owner} owner's."

  defp describe_workflows(sections) do
    Enum.map_join(sections, " ", &describe_section/1)
  end

  defp describe_section(%{owner: owner, items: []}), do: "The #{owner} owner has no workflows."

  defp describe_section(%{owner: owner, items: workflows}) do
    names = Enum.map_join(workflows, ", ", & &1["name"])
    "The #{owner} owner has these workflows: #{names}."
  end

  defp describe_open(%{workflow: nil, yaml: ""}), do: nil

  defp describe_open(%{workflow: workflow, name: name, yaml: yaml, problem: problem}) do
    opened = if workflow, do: "the workflow #{workflow["name"]}", else: "a new workflow"
    said = String.slice(yaml, 0, @yaml_shown)
    found = if problem, do: "\nThe check found: #{problem}", else: "\nThe check found no problem."

    "The person has #{opened} open, to save as #{name}. The editor holds:\n```yaml\n#{said}```#{found}"
  end

  defp describe_run(nil), do: nil

  defp describe_run(run) do
    jobs = Enum.map(run["jobs"] || [], &describe_job/1)

    PageChat.describe_list(
      jobs,
      "The person has the run #{run["id"]} open. It is #{run["status"]}. Its jobs:"
    )
  end

  defp describe_job(job) do
    failed = Enum.find(job["steps"], &(&1["conclusion"] == "failure"))
    error = if job["error"], do: " #{job["error"]}", else: ""
    "- #{job["id"]}: #{job["status"]}#{error}" <> describe_failed(failed)
  end

  defp describe_failed(nil), do: ""

  defp describe_failed(step),
    do:
      " The step #{step["name"]} failed. Its log ends:\n#{String.slice(step["log"], -@log_shown, @log_shown)}"

  defp describe_tool(owner),
    do:
      "To add or change a workflow for the person, call #{@tool} with the owner #{owner}. " <>
        "The page shows your workflow in its editor, and the person's Save lets your call go ahead."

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
          New workflow
        </.link>
      </:actions>
    </.head>
    <.problems problems={@problems} />
    <.index
      :if={!@run && !@workflow && @yaml == ""}
      sections={@sections}
      dashboard={@dashboard}
      page={@page}
    />
    <div class="policies workflows">
      <div class="policy-main">
        <.run_page
          :if={@run}
          run={@run}
          job={@job}
          now={@now}
          stats={@stats}
          person={@scope.principal.id}
          names={@names}
          back={
            path(%{dashboard: @dashboard, page: @page}, %{
              "owner" => @owner,
              "workflow" => @run["workflow"]
            })
          }
        />

        <.link
          :if={!@run && (@workflow || @yaml != "")}
          id="workflow-back"
          class="sub"
          patch={path(%{dashboard: @dashboard, page: @page}, %{"owner" => @owner})}
        >
          ← All workflows
        </.link>

        <div :if={@workflow && !@run} class="workflow-head">
          <h2 id="workflow-title">{@workflow["name"]}</h2>
          <.run_menu workflow={@workflow} />
        </div>

        <.summary
          :if={@workflow && !@run}
          workflow={@workflow}
          base_url={@base_url}
          section={Enum.find(@sections, &(&1.owner == @owner))}
          person={@scope.principal.id}
          names={@names}
          secrets={@secrets}
          secrets_page={link_secrets(@dashboard)}
        />

        <.section_card :if={@runs != [] && !@run} id="workflow-runs" title="Runs">
          <:facts>{say_shown(@runs)}</:facts>
          <.section_table id="workflow-run-rows" rows={@runs} row_id={&("run-" <> &1["id"])}>
            <:col :let={run} label="Run">
              <.link
                class="section-name"
                patch={
                  path(%{dashboard: @dashboard, page: @page}, %{
                    "owner" => @owner,
                    "workflow" => run["workflow"],
                    "run" => run["id"]
                  })
                }
              >
                {run["title"]}
              </.link>
              <small>{say_starter(run, @scope.principal.id, @names)}</small>
            </:col>
            <:col :let={run} label="Status">
              <span class={["pill", name_pill(run["status"])]}>{run["status"]}</span>
            </:col>
            <:col :let={run} label="Duration" numeric>{measure_run(run, @now)}</:col>
            <:col :let={run} label="Started" numeric>{ago(run["started_at"])}</:col>
          </.section_table>
        </.section_card>

        <RunStats.table :if={@stats} stats={@stats} />

        <form
          :if={!@run && (@workflow || @yaml != "")}
          id="workflow-form"
          class={["card", @call && "assisted"]}
          data-call={PageChat.name_call(@call)}
          phx-change="edit"
          phx-submit="save"
        >
          <header>
            <span :if={@workflow}>Workflow file</span>
            <span :if={!@workflow}>New workflow</span>
            <span :if={@workflow && @workflow["source"] == "config"} class="sub">
              from the deployment's configuration. Edit it here, then save it under a new name.
            </span>
          </header>
          <div class="body">
            <div :if={@call} id="workflow-call" class="call" role="status">
              <span
                :if={PageChat.name_call(@call) in ~w(working saving)}
                class="dot-pulse"
                aria-hidden="true"
              ></span>
              {PageChat.describe_call(@call, "workflow")}
              <button
                :if={PageChat.name_call(@call) == "waiting"}
                type="button"
                class="btn small"
                phx-click="discard"
              >
                Discard
              </button>
            </div>
            <div
              id={"workflow-editor-#{@revision}"}
              class="editor"
              phx-hook="YamlEditor"
              phx-update="ignore"
            >
              <pre class="code" aria-hidden="true"><code class="language-yaml">{@yaml}</code></pre>
              <textarea
                name="yaml"
                spellcheck="false"
                phx-debounce="300"
                aria-label="Workflow"
                phx-mounted={JS.ignore_attributes(["style"])}
              >{@yaml}</textarea>
            </div>
            <p :if={@problem} class="problem" role="alert">{@problem}</p>
            <p :if={!@problem} class="sub">
              The workflow is valid. See the
              <a
                href="https://wardrik.tech/reference/http-api/#workflows"
                target="_blank"
                rel="noopener"
              >workflow reference</a> for every key.
            </p>
            <div class="actions">
              <.owner_select
                :if={(!@workflow || @workflow["source"] == "config") and length(@sections) > 1}
                id="workflow-owner"
                sections={@sections}
                owner={@owner}
              />
              <label class="check" for="workflow-name">Name</label>
              <input id="workflow-name" type="text" name="name" value={@name} phx-debounce="300" />
              <button class="btn primary" type="submit" disabled={@problem != nil}>
                {YamlForm.say_save(@workflow, @name)}
              </button>
              <button
                :if={@workflow && @workflow["source"] == "runtime"}
                class="btn danger"
                type="button"
                phx-click="remove"
                data-confirm={"Remove #{@workflow["name"]}?"}
              >
                Remove
              </button>
            </div>
          </div>
        </form>
      </div>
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
      prompts={choose_prompts(@page.prompts, @workflows, @workflow, @run)}
    />
    """
  end

  attr :sections, :list, required: true
  attr :dashboard, :map, required: true
  attr :page, :any, required: true

  defp index(assigns) do
    ~H"""
    <.section_card id="workflow-list">
      <.section
        :for={section <- @sections}
        id={"workflows-" <> Owners.name_id(section)}
        label={section.name}
        count={length(section.items)}
        about={section.audience}
        open
      >
        <.section_empty :if={section.items == []}>None yet.</.section_empty>
        <.section_table
          :if={section.items != []}
          id={"workflow-rows-" <> Owners.name_id(section)}
          rows={section.items}
          even
        >
          <:col :let={workflow} label="Workflow">
            <.link
              class="section-name"
              patch={
                path(%{dashboard: @dashboard, page: @page}, %{
                  "owner" => section.owner,
                  "workflow" => workflow["name"]
                })
              }
            >
              <code>{workflow["name"]}</code>
            </.link>
            <small :if={workflow["workflow"]["description"]}>
              {workflow["workflow"]["description"]}
            </small>
          </:col>
          <:col :let={workflow} label="Starts on">
            {Enum.join(list_triggers(workflow["workflow"]), ", ")}
          </:col>
          <:col :let={workflow} label="Jobs">
            <span class="section-text">
              {Enum.join(WorkflowYaml.list_jobs(workflow["workflow"]), ", ")}
            </span>
          </:col>
          <:col :let={workflow} label="From">{YamlForm.name_source(workflow)}</:col>
        </.section_table>
      </.section>
    </.section_card>
    """
  end

  defp list_triggers(fields) do
    fields
    |> Map.get("on", %{})
    |> Map.keys()
  end

  attr :workflow, :map, required: true

  defp run_menu(assigns) do
    ~H"""
    <details id="workflow-run-menu" class="run-menu" phx-mounted={JS.ignore_attributes(["open"])}>
      <summary class="btn primary">Run workflow</summary>
      <form id="workflow-run" class="card" phx-submit="run">
        <div class="body">
          <div :for={{name, input} <- Enum.sort(declare_inputs(@workflow))} class="field">
            <label for={"input-#{name}"}>
              <code>{name}</code>
              <span :if={input["required"]} class="req">required</span>
            </label>
            <p :if={input["description"]} class="sub">{input["description"]}</p>
            <select :if={input["type"] == "choice"} id={"input-#{name}"} name={"inputs[#{name}]"}>
              <option
                :for={option <- input["options"] || []}
                value={option}
                selected={option == input["default"]}
              >
                {option}
              </option>
            </select>
            <input
              :if={input["type"] == "boolean"}
              id={"input-#{name}"}
              type="checkbox"
              name={"inputs[#{name}]"}
              value="true"
              checked={input["default"] == true}
            />
            <input
              :if={input["type"] not in ["choice", "boolean"]}
              id={"input-#{name}"}
              type="text"
              name={"inputs[#{name}]"}
              value={input["default"]}
              required={input["required"] == true}
            />
          </div>
          <div class="actions">
            <button class="btn primary" type="submit">Run</button>
          </div>
        </div>
      </form>
    </details>
    """
  end

  defp say_shown([_one]), do: "The latest run"
  defp say_shown(runs), do: "The latest #{length(runs)} runs"

  defp choose_prompts(%{empty: prompts}, [], nil, nil), do: prompts

  defp choose_prompts(%{failed: prompts}, _workflows, _workflow, %{"status" => "failure"}),
    do: prompts

  defp choose_prompts(%{open: prompts}, _workflows, workflow, _run) when workflow != nil,
    do: prompts

  defp choose_prompts(prompts, _workflows, _workflow, _run), do: Map.get(prompts, :any, [])

  defp say_starter(%{"trigger" => "webhook"}, _person, _names), do: "webhook"
  defp say_starter(%{"trigger" => "schedule-" <> _number}, _person, _names), do: "schedule"
  defp say_starter(run, person, names), do: Owners.name(run["principal"], person, names)

  defp say_step(step) do
    [measure_step(step), say_usage(step["usage"])]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join(", ")
  end

  defp measure_step(%{"started_at" => started, "finished_at" => finished})
       when is_binary(started) and is_binary(finished) do
    {:ok, from, _offset} = DateTime.from_iso8601(started)
    {:ok, to, _offset} = DateTime.from_iso8601(finished)

    to
    |> DateTime.diff(from, :millisecond)
    |> took()
  end

  defp measure_step(_step), do: ""

  defp say_usage(nil), do: ""

  defp say_usage(usage),
    do:
      "#{tokens(usage["input_tokens"] + usage["output_tokens"])} tokens, #{micro_usd(usage["micro_usd"])}"

  attr :run, :map, required: true
  attr :job, :string, default: nil
  attr :now, DateTime, required: true
  attr :stats, :map, default: nil
  attr :person, :string, required: true
  attr :names, :map, required: true
  attr :back, :string, required: true

  defp run_page(assigns) do
    ~H"""
    <section id="workflow-run-detail" class="run-page">
      <.link id="run-back" class="sub" patch={@back}>← {@run["workflow"]}</.link>
      <h2 id="run-title">{@run["title"]}</h2>
      <div id="run-summary" class="card run-summary">
        <div>
          <span class="sub">Started by</span>
          <span>{say_starter(@run, @person, @names)}, {ago(@run["started_at"])}</span>
        </div>
        <div>
          <span class="sub">Status</span>
          <span class={["pill", name_pill(@run["status"])]}>{@run["status"]}</span>
        </div>
        <div>
          <span class="sub">Duration</span>
          <span>{measure_run(@run, @now)}</span>
        </div>
        <div>
          <span class="sub">Run</span>
          <code>{@run["id"]}</code>
        </div>
        <div class="actions">
          <button
            :if={@run["status"] in ["running", "pending"]}
            type="button"
            class="btn small"
            phx-click="cancel"
          >
            Cancel
          </button>
          <button
            :if={@run["status"] == "failure"}
            type="button"
            class="btn small"
            phx-click="rerun"
          >
            Run failed jobs again
          </button>
        </div>
      </div>
      <div class="run-body">
        <nav id="run-job-list" class="card run-job-list" aria-label="The run's jobs">
          <span class="title">Jobs</span>
          <button
            :for={job <- @run["jobs"]}
            id={"run-job-" <> job["id"]}
            type="button"
            class={["run-job-link", job["status"], job["id"] == @job && "on"]}
            phx-click="job"
            phx-value-id={job["id"]}
            aria-pressed={to_string(job["id"] == @job)}
          >
            <span class="dot" aria-hidden="true"></span>
            <span class="text">{job["name"] || job["id"]}</span>
            <span class="sub">{RunGraph.last(job, @now)}</span>
          </button>
        </nav>
        <div class="run-main">
          <div class="card">
            <div class="body">
              <RunGraph.graph jobs={@run["jobs"]} open={@job} now={@now} stats={@stats} />
            </div>
          </div>
          <div class="card">
            <div class="body run-jobs">
              <.run_job :for={job <- @run["jobs"]} :if={job["id"] == @job} job={job} />
            </div>
          </div>
        </div>
      </div>
    </section>
    """
  end

  defp measure_run(%{"started_at" => started} = run, now) do
    {:ok, from, _offset} = DateTime.from_iso8601(started)

    run["finished_at"]
    |> read_finished(now)
    |> DateTime.diff(from, :millisecond)
    |> took()
  end

  defp read_finished(nil, now), do: now

  defp read_finished(finished, _now) do
    {:ok, to, _offset} = DateTime.from_iso8601(finished)
    to
  end

  attr :workflow, :map, required: true
  attr :base_url, :string, required: true
  attr :section, WardrikWeb.OwnerSection, default: nil
  attr :person, :string, required: true
  attr :names, :map, required: true
  attr :secrets, :list, required: true
  attr :secrets_page, :any, required: true

  defp summary(assigns) do
    fields = assigns.workflow["workflow"]

    assigns =
      assign(assigns, description: fields["description"], triggers: list_triggers(fields))

    ~H"""
    <section id="workflow-summary" class="card">
      <header>
        <span>Definition</span>
        <span :if={@triggers != []} class="sub">on: {Enum.join(@triggers, ", ")}</span>
      </header>
      <div class="body">
        <p :if={@description} class="about">{@description}</p>
        <RunGraph.plan :if={@workflow["jobs"] != []} jobs={@workflow["jobs"]} />
      </div>
      <dl id="workflow-facts" class="workflow-facts">
        <div :if={@section}>
          <dt>Owner</dt>
          <dd>{@section.name}. {@section.audience}.</dd>
        </div>
        <div>
          <dt>Runs act for</dt>
          <dd>{say_actor(@workflow, @triggers, @person, @names)}</dd>
        </div>
        <.hook :if={"webhook" in @triggers} url={write_hook(@base_url, @workflow)} />
        <div :if={@secrets != []}>
          <dt>Secrets</dt>
          <dd>
            <ul id="workflow-secrets" class="secret-checks">
              <li :for={check <- @secrets} id={"secret-" <> check["name"]}>
                <code>{check["name"]}</code>
                <span class={["pill", if(check["found"], do: "ok", else: "failed")]}>
                  {if check["found"], do: "found", else: "missing"}
                </span>
                <span class="sub">{say_check(check, @person, @names)}</span>
                <.link :if={!check["found"] && @secrets_page} navigate={@secrets_page}>
                  Open Secrets
                </.link>
              </li>
            </ul>
          </dd>
        </div>
      </dl>
    </section>
    """
  end

  defp say_actor(_workflow, triggers, _person, _names)
       when triggers in [[], ["workflow_dispatch"]],
       do: "The person who starts each run."

  defp say_actor(workflow, _triggers, person, names) do
    actor =
      workflow
      |> Map.get("saved_by")
      |> Kernel.||("deployment")
      |> Owners.name(person, names)

    "#{actor}, for runs that a webhook or a schedule starts. Runs a person starts act for them."
  end

  defp say_check(%{"found" => true, "use" => "webhook", "principal" => owner}, person, names),
    do: "Signs the webhook's requests. Saved under #{Owners.name(owner, person, names)}."

  defp say_check(%{"found" => true, "principal" => principal}, person, names),
    do: "Found for #{Owners.name(principal, person, names)}."

  defp say_check(%{"principal" => principal, "held_by" => held_by}, person, names) do
    needed = Owners.name(principal, person, names)

    [say_missing(needed), say_held(held_by, person, names), "Add it under #{needed}."]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join(" ")
  end

  defp say_missing(needed), do: "Missing for #{needed}."

  defp say_held([], _person, _names), do: ""

  defp say_held(held_by, person, names),
    do: "It's saved under #{Enum.map_join(held_by, ", ", &Owners.name(&1, person, names))}."

  defp link_secrets(%{settings: %{secrets: _source}} = dashboard),
    do: WardrikWeb.path(dashboard, [SettingPage.fetch!(:secrets).path])

  defp link_secrets(_dashboard), do: nil

  attr :url, :string, required: true

  defp hook(assigns) do
    ~H"""
    <div id="workflow-hook">
      <dt>Webhook URL</dt>
      <dd class="hook">
        <code>{@url}</code>
        <button type="button" class="btn small" data-copy={@url}>Copy</button>
      </dd>
    </div>
    """
  end

  defp write_hook(base_url, %{"owner" => owner, "name" => name}) do
    owner = URI.encode(owner, &URI.char_unreserved?/1)
    name = URI.encode(name, &URI.char_unreserved?/1)
    "#{base_url}/v1/owners/#{owner}/workflows/#{name}/hook"
  end

  attr :job, :map, required: true

  defp run_job(assigns) do
    ~H"""
    <section class="run-job">
      <h4>
        <span class={["pill", name_pill(@job["status"])]}>{@job["status"]}</span>
        <code>{@job["id"]}</code>
        <span :if={@job["matrix"]} class="sub">{Jason.encode!(@job["matrix"])}</span>
        <span :if={@job["attempt"] > 1} class="sub">attempt {@job["attempt"]}</span>
      </h4>
      <p :if={@job["error"]} class="problem">{@job["error"]}</p>
      <details :for={step <- @job["steps"]} open={step["conclusion"] == "failure"}>
        <summary>
          <span class={["pill", name_pill(step["conclusion"])]}>{step["conclusion"]}</span>
          {step["name"]}
          <span class="sub">{say_step(step)}</span>
        </summary>
        <pre :if={step["log"] != ""} class="code">{step["log"]}</pre>
        <.json :if={step["outputs"] != %{}} value={step["outputs"]} />
      </details>
      <div :if={@job["instances"]} class="run-instances">
        <.run_job :for={instance <- @job["instances"]} job={instance} />
      </div>
    </section>
    """
  end
end
