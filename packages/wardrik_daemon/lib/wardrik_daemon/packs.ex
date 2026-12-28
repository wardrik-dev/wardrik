defmodule WardrikDaemon.Packs do
  @moduledoc """
  Previews and installs packs for an owner. `POST /v1/owners/{owner}/packs/preview` and
  `POST /v1/owners/{owner}/packs` run them. See `WardrikDaemon.Pack` for the format.

      operations = WardrikDaemon.Operations.new(daemon, scope)

      {:ok, %{"agents" => [%{"name" => "release-watch", "id" => _id}]}} =
        WardrikDaemon.Packs.install(operations, %{
          "owner" => "acme",
          "files" => files,
          "answers" => %{"work" => "A Phoenix app", "projects" => "phoenixframework/phoenix"}
        })

  Installing runs one operation for each thing the pack saves, acting as the caller, in this order:

    1. `secrets.put` for each secret, `servers.put`, `apis.put`, `computers.put` and
       `notify_targets.put` for each entry the pack needs.
    2. `servers.put` for each of the owner's servers that an account slot uses and that lacks the
       slot's `server` settings. See `WardrikDaemon.Packs.Accounts`.
    3. `policies.put` for each policy, holding back the account names that another owner's
       servers lack. See `WardrikDaemon.Packs.Accounts`.
    4. `agents.create` for each agent, with its triggers, then `agent.file_put` for each of its
       files.
    5. `workflows.put` for each workflow.
    6. `agent.ask` with the pack's `first_ask`.

  Each operation checks the caller's permissions and records its change, so an install needs the
  same permissions as saving each part by hand.

    * A secret, server, API, computer or notify target that the owner already has under the same
      name is kept as it is.
    * A policy, an agent or a workflow whose name the owner's org already uses stops the install
      before anything is saved. A policy that the owner saved with the same rules is kept, so an install
      that stopped after it saved its policies can run again.
    * A credential that a computer or API needs, or a channel that an agent's `notify` posts to,
      that the owner doesn't have stops the install before anything is saved. See
      `WardrikDaemon.Packs.Requirements`.
    * When an operation fails, the install stops. What was saved before it stays, and the error
      says what was saved.
    * A pack's `local` settings must already be in the daemon's running configuration, or the
      install stops before anything is saved. See `WardrikDaemon.Packs.Local`.
    * `as` and `prefix` rename the pack's agents, policies, notify targets and workflows. See
      `WardrikDaemon.Pack.Names`.
  """

  alias Wardrik.Error
  alias WardrikDaemon.Operations
  alias WardrikDaemon.Owners
  alias WardrikDaemon.Pack
  alias WardrikDaemon.Packs.Plan
  alias WardrikDaemon.Packs.Step
  alias WardrikDaemon.Resolver
  alias WardrikDaemon.Settings

  @kinds ~w(servers apis computers notify_targets)

  @doc """
  Returns what installing the pack would do: its agents, their tools and triggers, its policies,
  what it needs, what is missing, and which names are taken. It saves nothing.
  """
  @spec preview(Operations.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def preview(%Operations{} = operations, input) do
    with {:ok, plan} <- plan(operations, input), do: {:ok, Plan.describe(plan)}
  end

  @doc """
  Installs the pack for `input["owner"]`. Returns the agents it made, what it saved and what it
  kept.
  """
  @spec install(Operations.t(), map()) :: {:ok, map()} | {:error, Error.t()}
  def install(%Operations{} = operations, input) do
    with {:ok, plan} <- plan(operations, input),
         :ok <- Plan.check_ready(plan),
         do: apply_plan(operations, plan)
  end

  defp plan(operations, %{"owner" => owner, "files" => files} = input) do
    wardrik = Wardrik.Instance.fetch!(operations.daemon.wardrik)

    with {:ok, read} <- read_pack(files),
         values = build_values(read, {owner, wardrik.timezone}, input),
         {:ok, pack} <- render_pack(read, values, input),
         {:ok, existing} <- list_existing(operations, owner, pack) do
      {:ok,
       Plan.new(pack,
         owner: owner,
         values: values,
         secrets: Map.get(input, "secrets", %{}),
         accounts: Map.get(input, "accounts", %{}),
         existing: existing,
         servers: list_servers(operations.daemon, owner, pack),
         config: operations.daemon.config,
         wardrik: wardrik
       )}
    end
  end

  defp read_pack(files) do
    case Pack.read(files) do
      {:ok, pack} -> {:ok, pack}
      {:error, why} -> {:error, Error.new(:invalid_request, "The pack #{why}.")}
    end
  end

  defp render_pack(pack, values, input) do
    opts = [as: input["as"], prefix: input["prefix"]]

    case Pack.render(pack, values, opts) do
      {:ok, rendered} -> {:ok, rendered}
      {:error, why} -> {:error, Error.new(:invalid_request, "The pack's #{why}.")}
    end
  end

  defp build_values(pack, {owner, timezone}, input) do
    defaults =
      for %{"name" => name, "default" => default} <- Map.get(pack.manifest, "inputs", []),
          into: %{},
          do: {name, to_string(default)}

    accounts =
      for {slot, servers} <- Map.get(input, "accounts", %{}),
          into: %{},
          do: {"accounts." <> slot, Enum.join(servers, ", ")}

    org = Owners.org(owner)

    %{"timezone" => timezone, "org" => org}
    |> Map.merge(defaults)
    |> Map.merge(accounts)
    |> Map.merge(Map.get(input, "answers", %{}))
  end

  defp list_existing(operations, owner, pack) do
    needs = Pack.needs(pack)
    kinds = Enum.filter(@kinds, &Map.has_key?(needs, &1))

    with {:ok, secrets} <- list_secrets(operations, owner, needs),
         {:ok, policies} <- list_policies(operations, owner),
         {:ok, agents} <- list_names(operations, "agents.find", owner, "agents"),
         {:ok, workflows} <- list_names(operations, "workflows.list", owner, "workflows"),
         {:ok, saved} <- list_saved(operations, owner, kinds) do
      {:ok,
       Map.merge(saved, %{
         "secrets" => secrets,
         "policies" => policies,
         "agents" => agents,
         "workflows" => workflows
       })}
    end
  end

  defp list_servers(daemon, owner, pack) do
    case Pack.needs(pack) do
      %{"accounts" => accounts} when map_size(accounts) > 0 -> list_reached(daemon, owner)
      _needs -> []
    end
  end

  defp list_reached(daemon, owner) do
    wardrik = Wardrik.Instance.fetch!(daemon.wardrik)

    daemon
    |> Resolver.list_servers(owner, Owners.org(owner))
    |> Map.values()
    |> Enum.map(&Wardrik.Owned.get(wardrik, Wardrik.Operations.Servers, &1))
    |> Enum.reject(&is_nil/1)
    |> Enum.map(
      &%{"name" => &1.name, "owner" => &1.owner, "source" => "runtime", "settings" => &1.settings}
    )
  end

  defp list_secrets(operations, owner, %{"secrets" => [_secret | _more]}),
    do: list_names(operations, "secrets.list", owner, "secrets")

  defp list_secrets(_operations, _owner, _needs), do: {:ok, []}

  defp list_policies(operations, owner) do
    with {:ok, %{"policies" => policies}} <-
           Operations.run(operations, "policies.list", %{"owner" => owner}),
         do: {:ok, Map.new(policies, &read_saved_policy(&1, owner))}
  end

  defp read_saved_policy(
         %{"name" => name, "owner" => owner, "source" => "runtime"} = entry,
         owner
       ),
       do: {name, entry["policy"]}

  defp read_saved_policy(%{"name" => name}, _owner), do: {name, nil}

  defp list_names(operations, id, owner, key) do
    with {:ok, %{^key => items}} <- Operations.run(operations, id, %{"owner" => owner}),
         do: {:ok, Enum.map(items, & &1["name"])}
  end

  defp list_saved(operations, owner, kinds) do
    Enum.reduce_while(kinds, {:ok, %{}}, fn kind, {:ok, saved} ->
      case Settings.list(operations, kind, owner) do
        {:ok, items} -> {:cont, {:ok, Map.put(saved, kind, Enum.map(items, & &1["name"]))}}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp apply_plan(operations, %Plan{} = plan) do
    with {:ok, saved} <- run_steps(operations, plan.steps, []),
         {:ok, agents, saved} <- create_agents(operations, plan, saved),
         {:ok, saved} <- run_steps(operations, Plan.workflow_steps(plan), saved),
         {:ok, saved} <- ask_first(operations, plan, agents, saved) do
      {:ok,
       %{
         "agents" => for({name, id} <- Enum.reverse(agents), do: %{"name" => name, "id" => id}),
         "saved" => for(step <- Enum.reverse(saved), do: Step.label(step)),
         "kept" => plan.kept
       }}
    end
  end

  defp run_steps(operations, steps, saved) do
    Enum.reduce_while(steps, {:ok, saved}, fn step, {:ok, saved} ->
      case Operations.run(operations, step.operation, step.input) do
        {:ok, _output} -> {:cont, {:ok, [step | saved]}}
        {:error, error} -> {:halt, {:error, explain_stop(step, error, saved)}}
      end
    end)
  end

  defp create_agents(operations, plan, saved) do
    Enum.reduce_while(plan.agents, {:ok, [], saved}, fn agent, {:ok, made, saved} ->
      case create_agent(operations, plan, agent, saved) do
        {:ok, id, saved} -> {:cont, {:ok, [{agent.name, id} | made], saved}}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp create_agent(operations, plan, agent, saved) do
    step = Plan.create_step(plan, agent)

    with {:ok, %{"id" => id}} <- run_create(operations, step, saved),
         {:ok, saved} <- run_steps(operations, Plan.file_steps(plan, agent, id), [step | saved]),
         do: {:ok, id, saved}
  end

  defp run_create(operations, step, saved) do
    case Operations.run(operations, step.operation, step.input) do
      {:ok, record} -> {:ok, record}
      {:error, error} -> {:error, explain_stop(step, error, saved)}
    end
  end

  defp ask_first(operations, plan, agents, saved) do
    steps = Plan.first_ask_steps(plan, Map.new(agents))
    run_steps(operations, steps, saved)
  end

  defp explain_stop(step, %Error{type: type, message: message}, saved) do
    done =
      case saved do
        [] ->
          "Nothing was saved."

        saved ->
          listed = for step <- Enum.reverse(saved), do: Step.describe(step)
          "Saved before it stopped: #{Enum.join(listed, ", ")}."
      end

    Error.new(type, "Installing stopped at #{Step.describe(step)}: #{message} #{done}")
  end
end
