defmodule WardrikDaemon.Authorizer do
  @moduledoc """
  The daemon's `Wardrik.Authorizer`. It decides with `config.yaml`'s `roles` and
  `bindings`, which say who may do what. See `WardrikDaemon.Config.Access`.

      Wardrik.start_link(
        name: MyAgents,
        authorizer: {WardrikDaemon.Authorizer, %{access: config.access, store: store}}
      )

    * A token's user is `user:` and their owner, such as `user:acme/@ana`, plus `group:NAME` for
      each of its groups.
    * An agent calling tools is `agent:NAME`. It gets its own bindings, never its owner's. An agent
      made from another agent, such as a person's own assistant made from `assistant`, gets that
      agent's bindings, because it has that agent's definition.
    * An agent may read itself, and set and remove its own triggers, without a binding. These are
      what its `self/*` tools do. Its policy decides whether each change waits for a person.
    * Everyone may do anything to what they own: their agents, secrets, servers, webhooks,
      computers, APIs and OAuth apps. See `WardrikDaemon.Owners`.
    * Marking an MCP server as trusted is `trust` on `mcp_server`. Owning the server doesn't allow
      it, so it needs a role.
    * A person's data, `{:person, owner}`, is theirs: they may export and erase it, and so may an
      app acting for them. Only `admin` covers another person's.
    * What a person owns is private. Their own roles cover it, and so do the roles of agents that
      they own. The only other role that covers it is `admin`.
    * Everyone manages their own connections.
    * Making an agent is `create` on `agent`. A rule with `names` doesn't allow it.
    * Removing a secret, MCP server, webhook, computer, API, channel, OAuth app, connection or token
      is `delete`.
    * A chat member acts as the user `WardrikDaemon.ChannelMembers` maps them to, in the groups
      that the channel names. They may only `ask`, `read`, `events` and decide, on the agents of
      the workspace's owner. Whoever asked for a turn may always decide its calls, and stop it.
    * An app acts for a person in its org, with everything that person owns. It never acts with a
      role a binding gives that person, and reaches nothing else. See `WardrikDaemon.Authenticator`.
    * An app's worker, with no person named, may `agent.serve` the agents of every person in the
      app's org. It may do nothing else, and it serves no org's agent.
    * Tokens are in no org: only a binding in `"*"` on `token` reaches them. Only the admin makes
      a token for `user:admin`.
    * An agent file acts with the bindings of the user that reload acts as. Its actor is
      `{:declaration, name}`, for example `{:declaration, "agents/triage.md"}`.
    * A workflow run acts as the person who started it, and can do what that person may do. The
      run's actor is `{:workflow, run_id}`. A run that a schedule or a webhook starts acts as the
      person who saved the workflow last, and starts with actor `{:trigger, "OWNER:NAME"}`. A run of a workflow in `workflows/` acts as the
      deployment, and may do anything, because only the admin writes those files.
    * An agent the daemon has no record of is not found. See `WardrikDaemon.AgentRecords`.
    * Everyone may read a failure, `failure.read`: only the key its message gave reads it, and that
      message is shown only where the failure was.

  Returns `{:error, :not_found}` where no binding reaches the resource's org, and
  `{:error, :forbidden}` where one does but no rule allows the verb.
  """

  @behaviour Wardrik.Authorizer

  alias Wardrik.Authorizer.Request
  alias WardrikDaemon.AgentRecords
  alias WardrikDaemon.Config.Access
  alias WardrikDaemon.Owners

  @admin Access.admin()
  @member ~w(ask read events)
  @asker_may ~w(decide approve deny cancel)
  @own ~w(agent.read agent.trigger_set agent.trigger_remove)

  @uses ~w(secret.use provider.use mcp_server.use notify_target.use policy.use computer.use api.use)
  @held [
    :secret,
    :mcp_server,
    :notify_target,
    :policy,
    :computer,
    :api,
    :channel,
    :provider,
    :knowledge,
    :workflow,
    :suggestion,
    :ceiling,
    :agents,
    :person
  ]

  @typedoc """
  The roles and bindings `config.yaml` declares, where agents' records are kept, and the orgs
  the daemon runs.
  """
  @type opts() :: %{
          required(:access) => Access.t(),
          required(:store) => Wardrik.Store.t(),
          optional(:orgs) => map()
        }

  @impl Wardrik.Authorizer
  @spec authorize(Request.t(), opts()) :: :ok | {:error, :forbidden | :not_found}
  def authorize(%Request{} = request, opts) do
    [decision] = authorize_many([request], opts)
    decision
  end

  @impl Wardrik.Authorizer
  @spec authorize_many([Request.t()], opts()) :: [:ok | {:error, :forbidden | :not_found}]
  def authorize_many(requests, opts) do
    opts = Map.put(opts, :records, read_records(opts.store, requests))
    Enum.map(requests, &check(&1, opts))
  end

  defp read_records(store, requests) do
    acting = for %Request{actor: {:agent, id}} <- requests, uniq: true, do: id
    acted_on = for %Request{resource: {:agent, id}} <- requests, uniq: true, do: id
    records = AgentRecords.fetch_many(store, Enum.uniq(acting ++ acted_on))

    originals =
      for id <- acting,
          %{from: from} <- [records[id]],
          from != nil,
          not is_map_key(records, from),
          do: from

    store
    |> AgentRecords.fetch_many(originals)
    |> Map.merge(records)
  end

  defp check(%Request{actor: {kind, _id}, principal: %{id: "deployment"}}, _opts)
       when kind in [:workflow, :trigger],
       do: :ok

  defp check(%Request{actor: {kind, _id}} = request, opts) when kind in [:workflow, :trigger],
    do: check(%{request | actor: nil}, opts)

  defp check(%Request{resource: {:agent, id}} = request, opts) do
    case Map.fetch(opts.records, id) do
      {:ok, record} -> decide(request, Map.put(opts, :record, record))
      :error -> {:error, :not_found}
    end
  end

  # What an owner holds is only found for an owner the daemon knows: the deployment, an org it
  # runs, or a person in one.
  defp check(%Request{resource: {kind, owner}} = request, opts) when kind in @held do
    if known?(owner, opts),
      do: decide(request, Map.put(opts, :record, nil)),
      else: {:error, :not_found}
  end

  defp check(%Request{} = request, opts), do: decide(request, Map.put(opts, :record, nil))

  defp known?("deployment", _opts), do: true

  defp known?(owner, %{orgs: orgs}) do
    with true <- Owners.valid?(owner) do
      org = Owners.org(owner)
      WardrikDaemon.Orgs.check_known(org, orgs) == :ok
    end
  end

  defp known?(owner, _opts), do: Owners.valid?(owner)

  defp decide(%Request{actor: {:app, _token}, principal: %{id: "app:" <> org}} = request, opts),
    do: serve(request, org, opts)

  defp decide(%Request{action: "failure.read"}, _opts), do: :ok

  defp decide(%Request{actor: {:channel, _name}} = request, opts), do: member(request, opts)

  defp decide(%Request{actor: {:agent, id}, resource: {:agent, id}, action: action}, _opts)
       when action in @own,
       do: :ok

  # A token for the admin is the admin's alone to make, whatever else may make tokens. Making a
  # token for an account needs rights on that very account.
  defp decide(
         %Request{action: "token.create", resource: {:token, "user:" <> id}} = request,
         opts
       )
       when id == @admin do
    case request do
      %Request{actor: nil, principal: %{id: @admin}} -> bind(request, opts)
      _anyone_else -> {:error, :forbidden}
    end
  end

  # What a trusted server returns no longer makes gated calls wait for a person, so a role decides.
  defp decide(%Request{action: "mcp_server.trust"} = request, opts), do: bind(request, opts)

  # Using what another owner holds, such as an OAuth app, is for its owner's people alone, and the
  # deployment's is for everyone. No role grants more.
  defp decide(%Request{action: action, resource: {_kind, owner}} = request, _opts)
       when action in @uses do
    if uses?(request.principal, owner), do: :ok, else: {:error, :forbidden}
  end

  defp decide(%Request{actor: {:app, _token}} = request, opts),
    do: if(owns?(%{request | actor: nil}, opts), do: :ok, else: {:error, :not_found})

  defp decide(%Request{} = request, opts),
    do: if(owns?(request, opts), do: :ok, else: bind(request, opts))

  defp serve(%Request{action: "agent.serve", resource: {:agent, _id}}, org, opts) do
    owner = opts.record.owner

    if Owners.user?(owner) and Owners.org(owner) == org,
      do: :ok,
      else: {:error, :not_found}
  end

  defp serve(_request, _org, _opts), do: {:error, :not_found}

  defp uses?(_principal, "deployment"), do: true
  defp uses?(%{id: id}, owner), do: Owners.valid?(id) and Owners.within?(id, owner)
  defp uses?(_principal, _owner), do: false

  defp owns?(%Request{actor: nil, principal: %{id: id}, resource: {:agent, _id}}, opts),
    do: opts.record.owner == id

  defp owns?(%Request{actor: nil, principal: %{id: id}, resource: {:connection, id}}, _opts),
    do: true

  # The deployment's own is in no org, so no one owns it.
  defp owns?(%Request{actor: nil, principal: %{id: id}, resource: {kind, id} = resource}, opts)
       when kind in [
              :secret,
              :mcp_server,
              :notify_target,
              :policy,
              :computer,
              :api,
              :channel,
              :provider,
              :knowledge,
              :workflow,
              :suggestion,
              :agents,
              :person
            ],
       do: Owners.org_of(opts.store, resource) != nil

  defp owns?(_request, _opts), do: false

  defp bind(request, %{access: %{roles: roles, bindings: bindings}} = opts) do
    org = find_org(request, opts)
    private = private?(request, opts.record)

    reaching =
      for binding <- bindings,
          reaches?(binding.org, org, request.resource),
          binding.role == @admin or not private,
          subjects = subjects(request, bind_in(binding.org, opts), opts),
          Enum.any?(binding.subjects, &(&1 in subjects)),
          do: Map.fetch!(roles, binding.role)

    cond do
      reaching == [] -> {:error, :not_found}
      Enum.any?(reaching, &allows?(&1, request, opts.record)) -> :ok
      true -> {:error, :forbidden}
    end
  end

  defp find_org(%Request{resource: {:agent, _id}}, opts), do: opts.record.org
  defp find_org(%Request{resource: resource}, opts), do: Owners.org_of(opts.store, resource)

  defp private?(%Request{resource: {:agent, _id}} = request, record),
    do: another_person?(record.owner, request.principal)

  defp private?(%Request{resource: {kind, owner}} = request, _record)
       when kind in [:connection | @held],
       do: another_person?(owner, request.principal)

  defp private?(_request, _record), do: false

  defp another_person?(owner, %{id: id}), do: Owners.user?(owner) and owner != id

  # A binding in deployment reaches what's in no org, but tokens, which only "*" reaches.
  defp reaches?("*", _org, _resource), do: true
  defp reaches?("deployment", nil, {:token, _id}), do: false
  defp reaches?("deployment", nil, _resource), do: true
  defp reaches?(bound, org, _resource), do: bound == org

  # A binding in deployment names agents of the deployment's own org.
  defp bind_in("deployment", opts), do: opts.access.home
  defp bind_in(org, _opts), do: org

  defp subjects(%Request{actor: {:agent, id}}, org, opts) do
    case Map.fetch(opts.records, id) do
      {:ok, %{org: ^org, name: name, from: from}} ->
        ["agent:" <> name | name_original(opts, from)]

      _elsewhere ->
        []
    end
  end

  defp subjects(%Request{actor: {:declaration, _file}} = request, org, opts),
    do: subjects(%{request | actor: nil}, org, opts)

  defp subjects(%Request{actor: nil, principal: principal}, _org, _opts),
    do: ["user:" <> principal.id | for(group <- groups(principal), do: "group:" <> group)]

  defp subjects(_request, _org, _opts), do: []

  defp name_original(_opts, nil), do: []

  defp name_original(opts, from) do
    case Map.fetch(opts.records, from) do
      {:ok, %{name: name}} -> ["agent:" <> name]
      :error -> []
    end
  end

  defp groups(%{attributes: attributes}), do: Map.get(attributes, :groups, [])

  defp allows?(rules, %Request{action: action, resource: {kind, id}}, record) do
    Enum.any?(rules, fn rule ->
      matches?(rule.verbs, verb(action)) and matches?(rule.kinds, kind(kind)) and
        named?(rule.names, kind, record || id)
    end)
  end

  defp kind(:agents), do: "agent"
  defp kind(kind), do: Atom.to_string(kind)

  # Agents are named by their names; making one names none.
  defp named?(nil, _kind, _named), do: true
  defp named?(_names, :agents, _owner), do: false
  defp named?(names, :agent, record), do: record.name in names
  defp named?(names, _kind, id), do: id in names

  defp matches?(allowed, value), do: "*" in allowed or value in allowed

  defp verb(action) do
    action
    |> String.split(".")
    |> List.last()
  end

  defp member(
         %Request{resource: {:agent, _id}, context: %{installation: %{owner: within}}} = request,
         opts
       ) do
    if within == "*" or Owners.within?(opts.record.owner, within),
      do: member(verb(request.action), request, opts),
      else: {:error, :not_found}
  end

  defp member(_request, _opts), do: {:error, :not_found}

  defp member(verb, request, opts) when verb in @member, do: as_user(request, opts)

  defp member(verb, %Request{principal: principal, context: context} = request, opts)
       when verb in @asker_may do
    if context[:asked_by] == principal.id, do: :ok, else: as_user(request, opts)
  end

  defp member(_verb, _request, _opts), do: {:error, :forbidden}

  # The member's user decides, with the user's own permissions.
  defp as_user(request, opts) do
    user = %{request | actor: nil}
    if owns?(user, opts), do: :ok, else: bind(user, opts)
  end
end
