defmodule WardrikDaemon.Pack.Names do
  @moduledoc """
  The names a pack's agents, policies, notify targets and workflows get when it's installed.

      {:ok, names} = WardrikDaemon.Pack.Names.new(pack, prefix: "mine-")
      pack = WardrikDaemon.Pack.Names.rename(names, pack)

    * `:prefix` puts its text before the name of every agent, policy, notify target and workflow.
    * `:as` gives the agent of a one-agent pack its name. A policy or notify target with the
      agent's name gets the new name too, and any other one gets the new name and `-` before its
      own, so `--as deps` makes the policy `strict` into `deps-strict`. Workflows are named the
      same way.
    * Without either, every name stays as the pack writes it.

  Renaming changes each place the pack names them: the agents' and policies' names, the `files/`
  folders, each agent's `policy`, `notify` and `workspace`, the notify targets' `agent`,
  `first_ask`, the `agent:NAME` entries in `local`, and each workflow's `name` and the `agent` of
  its steps.
  """

  alias WardrikDaemon.Pack

  @enforce_keys [:agents, :policies, :notify_targets, :workflows]
  defstruct @enforce_keys

  @typedoc "Each name's new name, by kind and old name."
  @type t() :: %__MODULE__{
          agents: %{String.t() => String.t()},
          policies: %{String.t() => String.t()},
          notify_targets: %{String.t() => String.t()},
          workflows: %{String.t() => String.t()}
        }

  @doc "Works out the new names for a rendered `pack`, from `:as` or `:prefix`."
  @spec new(Pack.t(), keyword()) :: {:ok, t()} | {:error, String.t()}
  def new(%Pack{} = pack, opts) do
    agents = Enum.map(pack.agents, & &1.name)
    policies = Enum.map(pack.policies, &elem(&1, 0))
    workflows = Enum.map(pack.workflows, &elem(&1, 0))

    targets =
      pack
      |> Pack.needs()
      |> Map.get("notify_targets", %{})
      |> Map.keys()

    with {:ok, rename} <- choose_rename(agents, opts[:as], opts[:prefix]) do
      {:ok,
       %__MODULE__{
         agents: map_names(agents, rename),
         policies: map_names(policies, rename),
         notify_targets: map_names(targets, rename),
         workflows: map_names(workflows, rename)
       }}
    end
  end

  @doc "Returns `pack` with every name changed as `names` says."
  @spec rename(t(), Pack.t()) :: Pack.t()
  def rename(%__MODULE__{} = names, %Pack{} = pack) do
    %Pack{
      texts: Map.new(pack.texts, fn {path, text} -> {rename_path(names, path), text} end),
      manifest: rename_manifest(names, pack.manifest),
      agents: Enum.map(pack.agents, &rename_agent(names, &1)),
      policies: Enum.map(pack.policies, fn {name, policy} -> {names.policies[name], policy} end),
      workflows: Enum.map(pack.workflows, &rename_workflow(names, &1))
    }
  end

  defp choose_rename(_agents, as, prefix) when is_binary(as) and is_binary(prefix),
    do: {:error, "agents take as or prefix, not both"}

  defp choose_rename([only], as, _prefix) when is_binary(as),
    do: {:ok, fn name -> if name == only, do: as, else: "#{as}-#{name}" end}

  defp choose_rename(agents, as, _prefix) when is_binary(as),
    do:
      {:error,
       "#{length(agents)} agents can't all be named #{as}: as names the agent of a one-agent " <>
         "pack, so give prefix instead"}

  defp choose_rename(_agents, nil, prefix) when is_binary(prefix),
    do: {:ok, &(prefix <> &1)}

  defp choose_rename(_agents, nil, nil), do: {:ok, & &1}

  defp map_names(names, rename), do: Map.new(names, &{&1, rename.(&1)})

  defp rename_path(names, "files/" <> rest) do
    case String.split(rest, "/", parts: 2) do
      [agent, path] -> "files/#{rename_name(names.agents, agent)}/#{path}"
      [_file] -> "files/" <> rest
    end
  end

  defp rename_path(_names, path), do: path

  defp rename_agent(names, %{name: name, fields: fields} = agent) do
    fields =
      fields
      |> update_present("policy", &rename_name(names.policies, &1))
      |> update_present("notify", &rename_notify(names, &1))
      |> update_present("workspace", &rename_mounts(names, &1))

    %{agent | name: names.agents[name], fields: fields}
  end

  defp rename_workflow(names, {name, fields}) do
    renamed = names.workflows[name]

    fields =
      fields
      |> Map.put("name", renamed)
      |> update_present("jobs", &rename_jobs(names, &1))

    {renamed, fields}
  end

  defp rename_jobs(names, jobs) when is_map(jobs),
    do:
      Map.new(jobs, fn {id, job} ->
        {id, update_present(job, "steps", &rename_steps(names, &1))}
      end)

  defp rename_jobs(_names, jobs), do: jobs

  defp rename_steps(names, steps) when is_list(steps),
    do:
      Enum.map(
        steps,
        &update_present(&1, "agent", fn agent -> rename_name(names.agents, agent) end)
      )

  defp rename_steps(_names, steps), do: steps

  defp rename_notify(names, %{"to" => to} = notify) when is_list(to),
    do: %{notify | "to" => Enum.map(to, &rename_name(names.notify_targets, &1))}

  defp rename_notify(_names, notify), do: notify

  defp rename_mounts(names, %{"shared" => shared} = workspace) when is_map(shared) do
    renamed =
      Map.new(shared, fn {mount, entry} ->
        {mount, update_present(entry, "agent", &rename_subject(names, &1))}
      end)

    %{workspace | "shared" => renamed}
  end

  defp rename_mounts(_names, workspace), do: workspace

  defp rename_manifest(names, manifest) do
    manifest
    |> update_present("first_ask", fn ask ->
      update_present(ask, "agent", &rename_name(names.agents, &1))
    end)
    |> update_present("needs", &rename_needs(names, &1))
  end

  defp rename_needs(names, needs) do
    needs
    |> update_present("notify_targets", &rename_targets(names, &1))
    |> update_present("local", &rename_local(names, &1))
  end

  defp rename_targets(names, targets) when is_map(targets) do
    Map.new(targets, fn {name, target} ->
      target = update_present(target, "agent", &rename_name(names.agents, &1))
      {rename_name(names.notify_targets, name), target}
    end)
  end

  defp rename_targets(_names, targets), do: targets

  defp rename_local(names, local) when is_map(local) do
    local
    |> update_present("workspace", &rename_shared(names, &1))
    |> update_present("bindings", &rename_bindings(names, &1))
  end

  defp rename_local(_names, local), do: local

  defp rename_shared(names, %{"shared" => shared} = workspace) when is_map(shared) do
    renamed =
      Map.new(shared, fn {agent, rule} ->
        {rename_subject(names, agent), rename_rule(names, rule)}
      end)

    %{workspace | "shared" => renamed}
  end

  defp rename_shared(_names, workspace), do: workspace

  defp rename_rule(names, rule) when is_map(rule) do
    Map.new(rule, fn
      {mode, agents} when is_list(agents) -> {mode, Enum.map(agents, &rename_subject(names, &1))}
      {mode, other} -> {mode, other}
    end)
  end

  defp rename_rule(_names, rule), do: rule

  defp rename_bindings(names, bindings) when is_list(bindings) do
    for binding <- bindings do
      update_present(binding, "subjects", fn subjects ->
        Enum.map(subjects, &rename_subject(names, &1))
      end)
    end
  end

  defp rename_bindings(_names, bindings), do: bindings

  defp rename_subject(names, "agent:" <> name), do: "agent:" <> rename_name(names.agents, name)
  defp rename_subject(_names, subject), do: subject

  defp rename_name(renamed, name) when is_binary(name), do: Map.get(renamed, name, name)
  defp rename_name(_renamed, name), do: name

  defp update_present(map, key, update) when is_map(map) and is_map_key(map, key),
    do: Map.update!(map, key, update)

  defp update_present(map, _key, _update), do: map
end
