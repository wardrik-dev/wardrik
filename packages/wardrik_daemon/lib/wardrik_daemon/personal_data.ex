defmodule WardrikDaemon.PersonalData do
  @moduledoc """
  Exports and erases what the deployment holds about one person, such as `acme/@ana`.

      {:ok, lines} = WardrikDaemon.PersonalData.export(daemon, "acme/@ana", by: scope)
      {:ok, %WardrikDaemon.PersonalData.Erasure{}} =
        WardrikDaemon.PersonalData.erase(daemon, "acme/@ana", by: scope)

  `inventory/2` finds what the person has: see `WardrikDaemon.PersonalData.Inventory`. The HTTP
  API's `GET` and `DELETE /v1/owners/{owner}/data` and the `wardrik person` commands run the
  operations `person.export` and `person.erase`, which check who may call them first.

  `export/3` returns the lines of an export as maps. The lines have the same framing as a store
  dump:

    1. `{"wardrik_personal_data": 1, "person": ..., "exported_at": ...}` comes first.
    2. One line for each thing found, with its `"type"`: `token` (name and expiry only), `agent`
       (with its definition), `conversation` (with its timeline), `file`, `knowledge`, `secret`
       (name and kind, never the value), `owned` (the kind and name of a saved setting, never its credentials), `suggestion`, `run`, `installation`,
       `shared_conversation` (a reference only) and `audit` (an entry where the person acted, or
       an app acted for them).
    3. `{"end": true}` comes last. An export without it isn't whole.

  `erase/3` removes everything the inventory finds, in this order, and every step runs for each
  person in the same way:

    1. It revokes the person's tokens.
    2. It stops and forgets the person's agents, with their conversations, files and records.
    3. It forgets the person's private conversations on other agents, with their digests.
    4. It deletes the person's secrets and connections from the vault.
    5. It removes what the person saved, through each kind's own remove operation.
    6. It deletes the person's suggestions, knowledge, chat installations and workflow runs.
    7. It deletes the event logs of the agents and conversations it forgot, in case an event
       was written while they stopped.
    8. It writes `wardrik.person.erased` to the audit, with how many of each it removed.

  An agent that a file in `agents/` declares is left, because the file defines it again. Erasure
  lists it in `kept`: delete the file, run `wardrik reload`, and erase again. A shared conversation
  that the person started is left too, because other people read it. Erasure lists it in `kept`, with
  the commands that clear it and delete its digest. Its events stay until the retention period ends.
  Running erasure again removes nothing more, so its counts are all zero once nothing that erasure
  finds is left.

  Erasure doesn't find what an agent that isn't the person's wrote to its other files, such as a
  note about the person. Read that agent's files, and delete the ones that hold it.

  The audit keeps the entries where the person acted until the retention period ends. Audit
  entries name who did what, never what anyone wrote.
  """

  alias Wardrik.Chat.Installations.Stored, as: Installations
  alias Wardrik.Error
  alias Wardrik.Operations.Conversations
  alias Wardrik.Operations.Conversations.Record
  alias Wardrik.Operations.Lifecycle
  alias Wardrik.Principal
  alias Wardrik.Workflows.Records
  alias Wardrik.Workspace.Files
  alias Wardrik.Workspace.Knowledge
  alias WardrikDaemon.AgentRecords
  alias WardrikDaemon.Operations
  alias WardrikDaemon.Owners
  alias WardrikDaemon.PersonalData.Erasure
  alias WardrikDaemon.PersonalData.Inventory
  alias WardrikDaemon.PersonalData.Kept
  alias WardrikDaemon.Tokens

  @version 1
  @audit_page 500

  @owned [
    {Wardrik.OAuth.Apps, "providers.remove"},
    {Wardrik.Operations.Servers, "servers.remove"},
    {Wardrik.Operations.NotifyTargets, "notify_targets.remove"},
    {Wardrik.Operations.Policies, "policies.remove"},
    {Wardrik.Operations.Workflows, "workflows.remove"},
    {WardrikDaemon.OwnedComputers, "computers.remove"},
    {WardrikDaemon.OwnedAPIs, "apis.remove"},
    {WardrikDaemon.OwnedChannels, "channels.remove"}
  ]

  @doc """
  Checks that `owner` is a person in an org, such as `acme/@ana`. An org and the deployment hold no
  personal data of their own, so they get an `invalid_request` error.
  """
  @spec check_person(String.t()) :: :ok | {:error, Error.t()}
  def check_person(owner) do
    if Owners.user?(owner),
      do: :ok,
      else: {:error, Error.new(:invalid_request, "#{owner} isn't a person: give an org/@person.")}
  end

  @doc "Returns what the deployment holds about the person `person`."
  @spec inventory(map(), String.t()) :: Inventory.t()
  def inventory(daemon, person) do
    wardrik = Wardrik.Instance.fetch!(daemon.wardrik)
    records = list_agent_records(daemon, person)
    agents = Enum.map(records, & &1.id)
    conversations = Conversations.list_saved(wardrik)

    tree = Knowledge.tree(person)
    tokens = list_tokens(daemon, person)

    %Inventory{
      agents: agents,
      conversations: find_conversations(conversations, person, agents, &private_to?/2),
      secrets: list_secrets(wardrik, person),
      owned: list_owned(wardrik, person),
      suggestions: list_suggestions(wardrik, person),
      knowledge: Files.paths(wardrik.store, tree),
      runs: list_runs(wardrik, person),
      installations: Installations.list_owned(wardrik.store, person),
      tokens: Enum.map(tokens, & &1.id),
      shared: find_conversations(conversations, person, agents, &started_shared?/2)
    }
  end

  @doc """
  Returns the lines of the person's export as maps, lazily. See the module's docs for the lines.
  `:by` is the scope that asked.
  """
  @spec export(map(), String.t(), by: Wardrik.Scope.t()) :: {:ok, Enumerable.t()}
  def export(daemon, person, opts) do
    %Wardrik.Scope{} = Keyword.fetch!(opts, :by)
    wardrik = Wardrik.Instance.fetch!(daemon.wardrik)
    inventory = inventory(daemon, person)
    exported_at = DateTime.to_iso8601(DateTime.utc_now())

    header = %{
      "wardrik_personal_data" => @version,
      "person" => person,
      "exported_at" => exported_at
    }

    tokens = list_tokens(daemon, person)
    records = list_agent_records(daemon, person)
    knowledge = list_files(wardrik, Knowledge.tree(person))

    parts = [
      [header],
      Stream.map(tokens, &token_line/1),
      Stream.flat_map(records, &agent_lines(wardrik, &1)),
      Stream.map(inventory.conversations, &conversation_line(wardrik, &1)),
      Stream.map(inventory.secrets, &secret_line/1),
      Stream.flat_map(@owned, &list_owned_lines(wardrik, &1, person)),
      Stream.map(inventory.suggestions, &suggestion_line(wardrik, person, &1)),
      Stream.map(knowledge, &knowledge_line/1),
      Stream.map(inventory.runs, &run_line(wardrik, &1)),
      Stream.map(inventory.installations, &installation_line/1),
      Stream.map(inventory.shared, &reference_line(wardrik, &1)),
      stream_audit(wardrik, person),
      [%{"end" => true}]
    ]

    {:ok, Stream.concat(parts)}
  end

  @doc """
  Erases what the deployment holds about the person `person`, in the order the module's docs give.
  `:by` is the scope that asked: what the person saved is removed through its operations,
  acting as `:by`, and the audit records that `:by` erased the person.
  """
  @spec erase(map(), String.t(), by: Wardrik.Scope.t()) ::
          {:ok, Erasure.t()} | {:error, Error.t()}
  def erase(daemon, person, opts) do
    scope = Keyword.fetch!(opts, :by)
    wardrik = Wardrik.Instance.fetch!(daemon.wardrik)
    found = inventory(daemon, person)

    {declared, records} =
      daemon
      |> list_agent_records(person)
      |> Enum.split_with(&AgentRecords.file?/1)

    agents = Enum.map(records, & &1.id)
    operations = Operations.new(daemon, scope)

    with :ok <- revoke_tokens(daemon, found.tokens),
         :ok <- forget_agents(wardrik, daemon, records),
         :ok <- forget_conversations(wardrik, found.conversations),
         :ok <- delete_secrets(wardrik, person, found.secrets),
         :ok <- remove_owned(operations, person, found.owned),
         :ok <- delete_suggestions(wardrik, person, found.suggestions),
         :ok <- Files.delete_tree(wardrik.store, Knowledge.tree(person)),
         :ok <- delete_installations(wardrik, found.installations),
         :ok <- delete_runs(wardrik, found.runs),
         :ok <- delete_logs(wardrik, agents ++ found.conversations) do
      removed = %{found | agents: agents, shared: []}
      kept = Enum.map(declared, &keep_declared/1) ++ Enum.map(found.shared, &keep_shared/1)
      erasure = %Erasure{person: person, removed: removed, kept: kept}
      record_erasure(%{scope | wardrik: wardrik}, erasure)
      {:ok, erasure}
    end
  end

  defp list_agent_records(daemon, person) do
    org = Owners.org(person)

    for record <- AgentRecords.in_org(daemon.store, org),
        record.owner == person,
        do: record
  end

  defp find_conversations(conversations, person, agents, wanted) do
    for %Record{agent: agent, id: id} = record <- conversations,
        agent not in agents,
        wanted.(record, person),
        do: {agent, id}
  end

  defp private_to?(%Record{access: {:private, ids}}, person), do: person in ids
  defp private_to?(%Record{}, _person), do: false

  defp started_shared?(%Record{access: :shared, sender: %{"id" => person}}, person), do: true
  defp started_shared?(%Record{}, _person), do: false

  defp list_secrets(wardrik, person) do
    vault = Wardrik.vault(wardrik)

    for {^person, name, kind} <- Wardrik.Vault.list(vault),
        do: {name, kind}
  end

  defp list_owned(wardrik, person) do
    for {kind, _remove} <- @owned,
        record <- Wardrik.Owned.own(wardrik, kind, person),
        do: {kind.kind(), record.name}
  end

  defp list_suggestions(wardrik, person) do
    wardrik
    |> Wardrik.Owned.own(Wardrik.Operations.Suggestions, person)
    |> Enum.map(& &1.name)
  end

  defp list_runs(wardrik, person) do
    for run <- Records.list(wardrik),
        person in [run.owner, run.principal.id],
        do: run.id
  end

  defp list_tokens(daemon, person) do
    subject = "user:" <> person

    for token <- Tokens.list(daemon.store),
        token.subject == subject,
        do: token
  end

  defp list_files(wardrik, tree), do: Files.list(wardrik.store, tree)

  defp token_line(token) do
    %{"type" => "token", "name" => token.name, "expires" => DateTime.to_iso8601(token.expires)}
  end

  defp agent_lines(wardrik, record) do
    definition =
      case Wardrik.Definitions.fetch(wardrik, record.id) do
        {:ok, definition} -> definition
        :error -> nil
      end

    agent = %{
      "type" => "agent",
      "id" => record.id,
      "name" => record.name,
      "source" => Atom.to_string(record.source),
      "definition" => definition
    }

    tree = Wardrik.Workspace.Agents.tree(record.id)
    keys = [{record.id, nil} | list_conversation_keys(wardrik, record.id)]

    conversations = Stream.map(keys, &conversation_line(wardrik, &1))

    files =
      wardrik
      |> list_files(tree)
      |> Stream.map(&file_line(record.id, &1))

    Stream.concat([[agent], conversations, files])
  end

  defp list_conversation_keys(wardrik, agent) do
    for %Record{id: id} <- Conversations.list_saved(wardrik, agent), do: {agent, id}
  end

  defp conversation_line(wardrik, {agent, id} = key) do
    events = Wardrik.events(wardrik)
    {timeline, _cursor} = Wardrik.EventLog.view(events, key, Wardrik.EventLog.Timeline)
    items = Wardrik.EventLog.Timeline.items(timeline)
    title = read_title(wardrik, key)

    %{
      "type" => "conversation",
      "agent" => agent,
      "conversation" => id,
      "title" => title,
      "items" => Wardrik.JSON.json(items)
    }
  end

  defp read_title(_wardrik, {_agent, nil}), do: nil

  defp read_title(wardrik, key) do
    case Conversations.fetch_saved(wardrik, key) do
      %Record{title: title} -> title
      nil -> nil
    end
  end

  defp file_line(agent, {path, file, _version}),
    do: %{"type" => "file", "agent" => agent, "path" => path, "content" => file.content}

  defp knowledge_line({path, file, _version}),
    do: %{"type" => "knowledge", "path" => path, "content" => file.content}

  defp secret_line({name, kind}),
    do: %{"type" => "secret", "name" => name, "kind" => Atom.to_string(kind)}

  defp list_owned_lines(wardrik, {kind, _remove}, person) do
    for record <- Wardrik.Owned.own(wardrik, kind, person),
        do: %{"type" => "owned", "kind" => kind.kind(), "name" => record.name}
  end

  defp suggestion_line(wardrik, person, name) do
    kind = Wardrik.Operations.Suggestions
    reference = Wardrik.Owned.reference(person, name)
    record = Wardrik.Owned.get(wardrik, kind, reference)
    %{"type" => "suggestion", "name" => name, "record" => kind.dump(record)}
  end

  defp run_line(wardrik, id) do
    run = Records.get(wardrik, id)
    %{"type" => "run", "id" => id, "run" => Records.dump(run)}
  end

  defp installation_line({channel, workspace}),
    do: %{"type" => "installation", "channel" => channel, "workspace" => workspace}

  defp reference_line(wardrik, {agent, id} = key) do
    %{
      "type" => "shared_conversation",
      "agent" => agent,
      "conversation" => id,
      "title" => read_title(wardrik, key)
    }
  end

  defp stream_audit(wardrik, person) do
    events = Wardrik.events(wardrik)

    0
    |> Stream.unfold(&read_audit_page(events, &1))
    |> Stream.flat_map(& &1)
    |> Stream.filter(&acted?(&1, person))
    |> Stream.map(&%{"type" => "audit", "entry" => &1})
  end

  defp read_audit_page(_events, :done), do: nil

  defp read_audit_page(events, at) do
    %{events: page, next: next} = Wardrik.EventLog.audit(events, after: at, limit: @audit_page)
    {page, continue_after(page, next)}
  end

  defp continue_after([], _next), do: :done
  defp continue_after(_page, next), do: next

  defp acted?(%{"data" => data}, person) do
    assumers =
      data
      |> Map.get("assumed_by", [])
      |> Enum.map(& &1["id"])

    get_in(data, ["actor", "id"]) == person or person in assumers
  end

  defp revoke_tokens(daemon, ids), do: Enum.each(ids, &Tokens.revoke(daemon.store, &1))

  defp forget_agents(wardrik, daemon, records) do
    Enum.reduce_while(records, :ok, fn record, :ok ->
      with :ok <- Lifecycle.forget_agent(wardrik, record.id),
           :ok <- AgentRecords.delete(daemon.store, record) do
        {:cont, :ok}
      else
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp forget_conversations(wardrik, keys) do
    keys
    |> Enum.map(&Lifecycle.forget_conversation(wardrik, &1))
    |> Enum.find(:ok, &match?({:error, _error}, &1))
  end

  defp delete_secrets(wardrik, person, secrets) do
    vault = Wardrik.vault(wardrik)
    principal = %Principal{id: person}

    secrets
    |> Enum.map(fn {name, _kind} -> Wardrik.Vault.delete(vault, principal, name) end)
    |> Enum.find(:ok, &match?({:error, _reason}, &1))
    |> describe_failure("A secret")
  end

  defp remove_owned(operations, person, owned) do
    removes = Map.new(@owned, fn {kind, remove} -> {kind.kind(), remove} end)

    owned
    |> Enum.map(fn {kind, name} ->
      Operations.run(operations, Map.fetch!(removes, kind), %{"owner" => person, "name" => name})
    end)
    |> Enum.find({:ok, nil}, &match?({:error, _error}, &1))
    |> then(fn
      {:ok, _removed} -> :ok
      {:error, error} -> {:error, error}
    end)
  end

  defp delete_suggestions(wardrik, person, names) do
    names
    |> Enum.map(&Wardrik.Owned.delete(wardrik, Wardrik.Operations.Suggestions, person, &1))
    |> Enum.find(:ok, &match?({:error, _reason}, &1))
    |> describe_failure("A suggestion")
  end

  defp delete_installations(wardrik, installations) do
    installations
    |> Enum.map(&Installations.delete_owned(wardrik.store, &1))
    |> Enum.find(:ok, &match?({:error, _reason}, &1))
    |> describe_failure("A chat installation")
  end

  defp delete_runs(wardrik, ids) do
    ids
    |> Enum.map(&Records.delete(wardrik, &1))
    |> Enum.find(:ok, &match?({:error, _reason}, &1))
    |> describe_failure("A workflow run")
  end

  defp delete_logs(wardrik, resources) do
    wardrik
    |> Wardrik.events()
    |> Wardrik.EventLog.delete(resources)
    |> describe_failure("An event log")
  end

  defp describe_failure(:ok, _what), do: :ok

  defp describe_failure({:error, reason}, what),
    do:
      {:error,
       Error.new(:unavailable, "#{what} wasn't deleted: #{Wardrik.Reason.message(reason)}")}

  defp keep_declared(record) do
    %Kept{
      what: "agent #{record.name} (#{record.id})",
      reason:
        "A file in agents/ declares it, so it comes back on the next reload. Delete the file, run wardrik reload, and erase again."
    }
  end

  defp keep_shared({agent, id}) do
    %Kept{
      what: "shared conversation #{id} of #{agent}",
      reason:
        "Other people read it. Clear it with wardrik agent clear #{agent} --conversation #{id}, " <>
          "then delete its digest, if it has one, with wardrik agent files rm #{agent} " <>
          "#{Wardrik.Digest.path(id)}. Its events stay until the retention period ends."
    }
  end

  defp record_erasure(scope, %Erasure{person: person, removed: removed}) do
    Wardrik.Operations.Changes.record_deployment(scope,
      type: "person.erased",
      subject: "owners/" <> person,
      data: %{"person" => %{"id" => person, "removed" => Inventory.count(removed)}}
    )
  end
end
