defmodule WardrikDaemon.Packs.Plan do
  @moduledoc """
  What installing a pack for an owner would do, worked out before anything is saved.
  `WardrikDaemon.Packs` shows it as a preview, and runs it to install.

    * `steps` - the operations that save the pack's secrets, servers, APIs, computers, notify
      targets, the account slots' server settings and policies, in that order.
    * `agents` - each agent, with its tools as the pack's accounts make them. Each `SLOT/*` in
      its tools becomes `SERVER/*` for each server the caller gave for that account slot.
    * `policies` - the pack's policies. For each server that the install can't change, the
      policy of each agent that uses it refuses the account's `except` names and asks a person
      before its `gated` names.
    * `kept` - what the owner already has under the same name, which the install keeps. A
      policy is kept only when the owner's saved policy is the same as the pack's, for example after
      an install that stopped partway.
    * `missing` - the inputs, secrets and account slots the caller hasn't given, the servers
      the account slots name that don't exist or whose names no policy of the pack can hold back
      (see `WardrikDaemon.Packs.Accounts`), the credentials and channels that the pack relies on and
      the owner lacks (see `WardrikDaemon.Packs.Requirements`), and the `local` settings that the
      daemon's configuration doesn't hold (see `WardrikDaemon.Packs.Local`).
    * `taken` - the agents, policies and workflows whose names the owner's org already uses,
      except a policy that is kept.
  """

  alias Wardrik.Error
  alias WardrikDaemon.Pack
  alias WardrikDaemon.Packs.Accounts
  alias WardrikDaemon.Packs.Local
  alias WardrikDaemon.Packs.Requirements
  alias WardrikDaemon.Packs.Step

  @kinds %{
    "servers" => "servers.put",
    "apis" => "apis.put",
    "computers" => "computers.put",
    "notify_targets" => "notify_targets.put"
  }

  @enforce_keys [:pack, :owner, :steps, :agents, :policies, :kept, :missing, :taken]
  defstruct @enforce_keys

  @type t() :: %__MODULE__{
          pack: Pack.t(),
          owner: String.t(),
          steps: [Step.t()],
          agents: [Pack.agent()],
          policies: [{String.t(), map()}],
          kept: [map()],
          missing: %{String.t() => [String.t()]},
          taken: %{String.t() => [String.t()]}
        }

  @doc """
  Works out the plan for installing the rendered `pack`, for `:owner`.

  ## Options

    * `:owner` - required. Whom the pack is installed for.
    * `:values` - required. Each placeholder's value: the answers, the defaults, `timezone`, `org`
      and `accounts.SLOT`.
    * `:secrets` - required. Each secret's value, by name.
    * `:accounts` - required. The servers each account slot uses, by slot.
    * `:existing` - required. The names the owner already uses, by kind: `secrets`, `agents`,
      `workflows`, and each of `servers`, `apis`, `computers` and `notify_targets` the pack needs. Under
      `policies`, the owner's saved policies, by name.
    * `:servers` - required. The owner's servers, in the shape that `servers.list` answers.
    * `:config` - required. The daemon's running `WardrikDaemon.Config`.
    * `:wardrik` - required. The running `Wardrik`, which holds the OAuth apps, the broker and the
      channels' workspaces.
  """
  @spec new(Pack.t(), keyword()) :: t()
  def new(%Pack{} = pack, opts) do
    owner = Keyword.fetch!(opts, :owner)
    existing = Keyword.fetch!(opts, :existing)
    accounts = Keyword.fetch!(opts, :accounts)
    config = Keyword.fetch!(opts, :config)
    needs = Pack.needs(pack)
    expanded = Enum.map(pack.agents, &expand_tools(&1, accounts))
    secrets = plan_secrets(pack, Keyword.fetch!(opts, :secrets), existing)
    saved = plan_saved(pack, owner, existing)

    servers =
      needs
      |> Map.get("accounts", %{})
      |> Accounts.plan(
        owner: owner,
        accounts: accounts,
        servers: Keyword.fetch!(opts, :servers),
        declared: config.mcp
      )

    held = hold_back(expanded, pack.policies, servers.held)
    agents = held.agents
    secret_steps = build_secret_steps(secrets.save, owner)
    policies = plan_policies(held.policies, existing["policies"])
    policy_steps = build_policy_steps(policies.save, owner)

    requirements =
      Requirements.list_missing(saved.steps, agents,
        wardrik: Keyword.fetch!(opts, :wardrik),
        owner: owner
      )

    local =
      needs
      |> Map.get("local", %{})
      |> Local.list_missing(config)

    %__MODULE__{
      pack: pack,
      owner: owner,
      steps: secret_steps ++ saved.steps ++ servers.steps ++ policy_steps,
      agents: agents,
      policies: held.policies,
      kept: secrets.kept ++ saved.kept ++ policies.kept,
      missing: %{
        "inputs" => list_missing_inputs(pack, Keyword.fetch!(opts, :values)),
        "secrets" => secrets.missing,
        "accounts" => list_missing_accounts(pack, accounts),
        "servers" => servers.missing ++ held.missing,
        "credentials" => requirements["credentials"],
        "channels" => requirements["channels"],
        "local" => local
      },
      taken: %{
        "agents" => list_taken(agents, & &1.name, existing["agents"]),
        "policies" => list_taken(policies.save, &elem(&1, 0), Map.keys(existing["policies"])),
        "workflows" => list_taken(pack.workflows, &elem(&1, 0), existing["workflows"])
      }
    }
  end

  @doc """
  Returns `:ok` when the pack can be installed: the daemon's configuration holds its `local`
  settings, nothing else is missing, no name is taken, and each workflow is a valid
  `Wardrik.Workflow`.
  """
  @spec check_ready(t()) :: :ok | {:error, Error.t()}
  def check_ready(%__MODULE__{} = plan) do
    with :ok <- check_local(plan),
         :ok <- check_given(plan),
         :ok <- check_free(plan),
         do: check_workflows(plan)
  end

  @doc "Returns the step that creates `agent` for the plan's owner."
  @spec create_step(t(), Pack.agent()) :: Step.t()
  def create_step(%__MODULE__{owner: owner}, agent) do
    input =
      Map.merge(agent.fields, %{
        "owner" => owner,
        "name" => agent.name,
        "instructions" => agent.instructions
      })

    %Step{operation: "agents.create", name: agent.name, input: input}
  end

  @doc "Returns the steps that copy `agent`'s files into the workspace of the agent `id`."
  @spec file_steps(t(), Pack.agent(), String.t()) :: [Step.t()]
  def file_steps(%__MODULE__{pack: pack}, agent, id) do
    for %{agent: name, path: path, content: content} <- Pack.files(pack),
        name == agent.name,
        do: %Step{
          operation: "agent.file_put",
          name: "#{name}/#{path}",
          input: %{"agent" => id, "path" => path, "content" => content}
        }
  end

  @doc "Returns the steps that save the pack's workflows for the plan's owner."
  @spec workflow_steps(t()) :: [Step.t()]
  def workflow_steps(%__MODULE__{pack: pack, owner: owner}) do
    for {name, fields} <- pack.workflows,
        do: %Step{
          operation: "workflows.put",
          name: name,
          input: %{"owner" => owner, "name" => name, "workflow" => fields}
        }
  end

  @doc "Returns the step that sends the pack's `first_ask`, given each made agent's ID by name."
  @spec first_ask_steps(t(), %{String.t() => String.t()}) :: [Step.t()]
  def first_ask_steps(%__MODULE__{pack: pack}, ids) do
    case pack.manifest do
      %{"first_ask" => %{"agent" => name, "message" => message}} when is_map_key(ids, name) ->
        input = %{"agent" => Map.fetch!(ids, name), "content" => message}
        [%Step{operation: "agent.ask", name: name, input: input}]

      _manifest ->
        []
    end
  end

  @doc "Returns the plan in the shape that the preview shows."
  @spec describe(t()) :: map()
  def describe(%__MODULE__{pack: pack} = plan) do
    manifest = pack.manifest

    %{
      "name" => manifest["name"],
      "version" => manifest["version"],
      "summary" => manifest["summary"],
      "inputs" => Map.get(manifest, "inputs", []),
      "agents" => Enum.map(plan.agents, &describe_agent/1),
      "policies" =>
        Enum.map(plan.policies, fn {name, policy} -> %{"name" => name, "policy" => policy} end),
      "workflows" =>
        Enum.map(pack.workflows, fn {name, fields} -> %{"name" => name, "workflow" => fields} end),
      "needs" => Pack.needs(pack),
      "saves" => Enum.map(plan.steps, &Step.label/1),
      "kept" => plan.kept,
      "missing" => plan.missing,
      "taken" => plan.taken,
      "first_ask" => manifest["first_ask"]
    }
  end

  defp expand_tools(%{fields: %{"tools" => tools} = fields} = agent, accounts)
       when is_list(tools) do
    expanded = Enum.flat_map(tools, &expand_tool(&1, accounts))
    %{agent | fields: %{fields | "tools" => expanded}}
  end

  defp expand_tools(agent, _accounts), do: agent

  defp expand_tool(tool, accounts) when is_binary(tool) do
    with [slot, "*"] <- String.split(tool, "/", parts: 2),
         {:ok, servers} <- Map.fetch(accounts, slot) do
      Enum.map(servers, &"#{&1}/*")
    else
      _not_an_account -> [tool]
    end
  end

  defp expand_tool(tool, _accounts), do: [tool]

  defp plan_secrets(pack, given, existing) do
    {kept, new} =
      pack
      |> Pack.needs()
      |> Map.get("secrets", [])
      |> Enum.split_with(&(&1["name"] in existing["secrets"]))

    {save, missing} =
      Enum.split_with(new, &(&1["generate"] == true or Map.has_key?(given, &1["name"])))

    %{
      save:
        Enum.map(
          save,
          &%{name: &1["name"], purpose: choose_purpose(&1), value: choose_value(&1, given)}
        ),
      kept: Enum.map(kept, &%{"operation" => "secrets.put", "name" => &1["name"]}),
      missing: Enum.map(missing, & &1["name"])
    }
  end

  defp choose_value(%{"generate" => true}, _given) do
    32
    |> :crypto.strong_rand_bytes()
    |> Base.url_encode64(padding: false)
  end

  defp choose_value(%{"name" => name}, given), do: Map.fetch!(given, name)

  defp choose_purpose(%{"for" => purpose}), do: purpose
  defp choose_purpose(%{"generate" => true}), do: "signing_secret"
  defp choose_purpose(_secret), do: "api_key"

  defp build_secret_steps(secrets, owner) do
    for secret <- secrets,
        do: %Step{
          operation: "secrets.put",
          name: secret.name,
          input: %{
            "owner" => owner,
            "name" => secret.name,
            "value" => secret.value,
            "purpose" => secret.purpose
          }
        }
  end

  defp plan_saved(pack, owner, existing) do
    needs = Pack.needs(pack)

    entries =
      for {kind, operation} <- Enum.sort(@kinds),
          listed = Map.get(needs, kind, %{}),
          {name, entry} <- Enum.sort(listed),
          do: {kind, operation, name, entry}

    {kept, saved} =
      Enum.split_with(entries, fn {kind, _operation, name, _entry} ->
        name in Map.get(existing, kind, [])
      end)

    %{
      steps:
        Enum.map(saved, fn {_kind, operation, name, entry} ->
          input = Map.merge(entry, %{"owner" => owner, "name" => name})
          %Step{operation: operation, name: name, input: input}
        end),
      kept:
        Enum.map(kept, fn {_kind, operation, name, _entry} ->
          %{"operation" => operation, "name" => name}
        end)
    }
  end

  defp hold_back(agents, policies, held) do
    start = %{agents: agents, policies: policies, missing: []}
    Enum.reduce(held, start, &hold_server/2)
  end

  defp hold_server({server, names}, held) do
    held.agents
    |> Enum.filter(&("#{server}/*" in List.wrap(&1.fields["tools"])))
    |> Enum.reduce(held, &hold_names(&2, &1, server, names))
  end

  defp hold_names(held, agent, server, names) do
    policy = agent.fields["policy"]

    cond do
      is_map(policy) ->
        changed = put_in(agent.fields["policy"], add_rules(policy, server, names))
        %{held | agents: Enum.map(held.agents, &if(&1.name == agent.name, do: changed, else: &1))}

      List.keymember?(held.policies, policy, 0) ->
        %{held | policies: update_policy(held.policies, policy, &add_rules(&1, server, names))}

      true ->
        %{held | missing: Enum.uniq(held.missing ++ [names.why])}
    end
  end

  defp update_policy(policies, name, fun),
    do:
      Enum.map(policies, fn
        {^name, policy} -> {name, fun.(policy)}
        other -> other
      end)

  defp add_rules(policy, server, %{except: except, gated: gated}) do
    policy
    |> add_patterns("deny", server, except, "The pack leaves this tool out.")
    |> add_patterns("ask", server, gated, "The pack asks a person before this tool runs.")
  end

  defp add_patterns(policy, _key, _server, [], _message), do: policy

  defp add_patterns(policy, key, server, names, message) do
    patterns = Enum.map(names, &"#{server}/#{&1}")

    Map.update(policy, key, Map.new(patterns, &{&1, message}), fn
      rules when is_list(rules) -> Enum.uniq(rules ++ patterns)
      rules -> Map.merge(Map.new(patterns, &{&1, message}), rules)
    end)
  end

  defp plan_policies(policies, saved) do
    {kept, save} = Enum.split_with(policies, fn {name, policy} -> saved[name] == policy end)

    %{
      save: save,
      kept:
        Enum.map(kept, fn {name, _policy} -> %{"operation" => "policies.put", "name" => name} end)
    }
  end

  defp build_policy_steps(policies, owner) do
    for {name, policy} <- policies,
        do: %Step{
          operation: "policies.put",
          name: name,
          input: %{"owner" => owner, "name" => name, "policy" => policy}
        }
  end

  defp list_missing_inputs(pack, values) do
    pack
    |> Pack.input_names()
    |> Enum.reject(&Map.has_key?(values, &1))
  end

  defp list_missing_accounts(pack, accounts) do
    pack
    |> Pack.needs()
    |> Map.get("accounts", %{})
    |> Map.keys()
    |> Enum.reject(&match?([_server | _more], Map.get(accounts, &1)))
    |> Enum.sort()
  end

  defp list_taken(items, name_of, names) do
    for item <- items, name = name_of.(item), name in names, do: name
  end

  defp describe_agent(agent) do
    fields = agent.fields

    %{
      "name" => agent.name,
      "description" => fields["description"],
      "tools" => Map.get(fields, "tools", []),
      "policy" => fields["policy"],
      "triggers" => Map.get(fields, "triggers", [])
    }
  end

  defp check_local(%__MODULE__{missing: %{"local" => []}}), do: :ok

  defp check_local(%__MODULE__{missing: %{"local" => local}}) do
    listed = Enum.join(local, ", ")

    {:error,
     Error.new(
       :invalid_request,
       "The daemon's config.yaml doesn't hold these settings that the pack needs, so nothing " <>
         "was saved: #{listed}. `wardrik pack install` adds them to config.yaml and restarts " <>
         "the daemon before it installs the pack."
     )}
  end

  defp check_given(%__MODULE__{missing: missing}) do
    case Enum.reject(missing, fn {_kind, names} -> names == [] end) do
      [] ->
        :ok

      gaps ->
        listed =
          Enum.map_join(gaps, "; ", fn {kind, names} -> "#{kind}: #{Enum.join(names, ", ")}" end)

        {:error, Error.new(:invalid_request, "The install is missing #{listed}.")}
    end
  end

  defp check_workflows(%__MODULE__{pack: pack}) do
    Enum.find_value(pack.workflows, :ok, fn {name, fields} ->
      case Wardrik.Workflow.decode(fields) do
        {:ok, _workflow} -> nil
        {:error, why} -> {:error, refuse_workflow(name, why)}
      end
    end)
  end

  defp refuse_workflow(name, why),
    do:
      Error.new(
        :invalid_request,
        "The workflow #{name} doesn't read, so nothing was saved: #{why}."
      )

  defp check_free(%__MODULE__{taken: taken}) do
    case Enum.reject(taken, fn {_kind, names} -> names == [] end) do
      [] ->
        :ok

      clashes ->
        listed =
          Enum.map_join(clashes, "; ", fn {kind, names} ->
            "#{kind}: #{Enum.join(names, ", ")}"
          end)

        {:error,
         Error.new(
           :conflict,
           "The owner's org already uses these names, so nothing was saved: #{listed}."
         )}
    end
  end
end
