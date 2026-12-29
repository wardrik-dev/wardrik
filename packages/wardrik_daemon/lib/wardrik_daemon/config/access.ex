defmodule WardrikDaemon.Config.Access do
  @kinds ~w(agent api ceiling channel computer connection deployment knowledge mcp_server notify_target person policy provider runner secret suggestion token workflow)

  @rule [
    verbs: [
      type: {:list, :string},
      required: true,
      doc: "The actions' verbs, after the dot: `ask` for `agent.ask`, or `\"*\"` for every verb."
    ],
    kinds: [
      type: {:list, {:in, @kinds ++ ["*"]}},
      required: true,
      doc:
        "The resources' kinds: #{Enum.map_join(@kinds, ", ", &"`#{&1}`")}, or `\"*\"` for " <>
          "every kind."
    ],
    names: [
      type: {:list, :string},
      doc:
        "The resources, exactly: agents by name, such as `triage`, and the rest by ID. Every one " <>
          "unless set."
    ]
  ]

  @role [rules: [type: {:list, {:map, :string, :any}}, required: true]]

  @binding [
    org: [
      type: :string,
      required: true,
      doc:
        "The org it holds in, `deployment` for the deployment's own resources, or `\"*\"` for " <>
          "every org and the deployment."
    ],
    role: [type: :string, required: true, doc: "One of `roles`."],
    subjects: [
      type: {:list, {:custom, __MODULE__, :subject, []}},
      required: true,
      doc:
        "Who it gives the role to: a user, such as `user:acme/@ana`; `group:NAME`; or `agent:NAME` " <>
          "for the agent of that name in the binding's org. In `deployment`, an agent is the " <>
          "deployment's own org's."
    ]
  ]

  # The moduledoc lists the options from the schema above.
  # credo:disable-for-next-line Credo.Check.Readability.StrictModuleLayout
  @moduledoc """
  Reads `config.yaml`'s `roles` and `bindings`, which say who may do what.

      roles:
        reader: {rules: [{verbs: [read, events], kinds: [agent]}]}
      bindings:
        - {org: payments, role: operator, subjects: [user:payments/@ana, group:payments-eng]}
        - {org: payments, role: reader, subjects: [agent:triage]}

  ## Rules

  #{NimbleOptions.docs(NimbleOptions.new!(@rule))}

  ## Bindings

  #{NimbleOptions.docs(NimbleOptions.new!(@binding))}

  ## Notes

    * A verb is the part of an operation after the dot: `ask` for `agent.ask`.
    * Making an agent is `create` on `agent`. A rule with `names` doesn't allow it.
    * Removing a secret, MCP server, webhook, OAuth app, connection or token is `delete`, such as
      `secret.delete`. Adding one doesn't allow it.
    * `admin` is every verb on every kind. `user:admin`, the `wardrik` command, holds it in `"*"`.
      `roles` can't declare it.
    * `operator` is every verb on every kind, unless `roles` declares it.
    * `workers` and `maintainer` are the roles `wardrik init` binds the assistant to, unless
      `roles` declares them. In an org, `workers` makes, changes, asks, stops and forgets the
      org's agents, reads, saves and removes its servers, notify targets, OAuth apps, computers,
      APIs, channels, policies and knowledge, saves, removes and runs its workflows, reads and makes
      its suggestions, and lists its secrets by name. In `deployment`, `maintainer` reads the nodes, resource use and audit, saves
      the settings and model prices, reloads `config.yaml`, moves agents between nodes, saves and
      removes what every org uses, saves, removes and runs the deployment's workflows, reads and
      makes the deployment's suggestions, and lists secrets by name. A release can add to both.
    * Neither role allows `decide` on `suggestion`: a person accepts or declines a suggestion,
      and accepting it runs its steps as that person.
    * Neither role allows `use` on `runner`, which runs a workflow's `run:` steps on a machine.
      Runners belong to the deployment, so only a binding in `deployment` or `"*"` can allow it.
    * Only `admin` covers what other people own. The other roles cover what the org owns.
    * Tokens are in no org. A token acts as its subject, so give `token` sparingly, with `names`.
      Only the admin makes a token for `user:admin`.
    * A binding in `deployment` reaches what's in no org but tokens: the deployment's nodes,
      runtime and audit, and its own servers, secrets, notify targets and OAuth apps. It may name
      an agent of the deployment's own org, which a binding in `"*"` can't.

  See `WardrikDaemon.Authorizer`.
  """

  alias WardrikDaemon.AgentRecords
  alias WardrikDaemon.Config.Options
  alias WardrikDaemon.Owners

  @admin "admin"
  @everything %{verbs: ["*"], kinds: ["*"], names: nil}

  @workers [
    %{
      verbs: ~w(create define trigger_set trigger_remove trigger_pause trigger_resume
                instructions_set context_set notify_set describe read ask events stop cancel clear
                forget),
      kinds: ["agent"],
      names: nil
    },
    %{
      verbs: ["read", "put", "delete"],
      kinds: ~w(mcp_server notify_target provider policy computer knowledge api channel),
      names: nil
    },
    %{verbs: ~w(read put delete run), kinds: ["workflow"], names: nil},
    %{verbs: ["read", "put"], kinds: ["suggestion"], names: nil},
    %{verbs: ["read"], kinds: ["secret"], names: nil}
  ]

  @maintainer [
    %{
      verbs: ~w(nodes runtime audit activity read save put delete reload move),
      kinds: ["deployment"],
      names: nil
    },
    %{
      verbs: ["read", "put", "delete"],
      kinds: ~w(mcp_server notify_target provider computer api channel policy knowledge),
      names: nil
    },
    %{verbs: ~w(read put delete run), kinds: ["workflow"], names: nil},
    %{verbs: ["read", "put"], kinds: ["suggestion"], names: nil},
    %{verbs: ["read"], kinds: ["secret"], names: nil}
  ]

  @built_in %{"operator" => [@everything], "workers" => @workers, "maintainer" => @maintainer}

  @type rule() :: %{verbs: [String.t()], kinds: [String.t()], names: [String.t()] | nil}
  @type binding() :: %{org: String.t(), role: String.t(), subjects: [String.t()]}
  @type t() :: %{
          roles: %{String.t() => [rule()]},
          bindings: [binding()],
          home: String.t() | nil
        }

  @doc "Returns the deployment's admin as a principal ID."
  @spec admin() :: String.t()
  def admin, do: @admin

  @doc """
  Returns the roles and bindings, with the admin's. Bindings may name only `orgs`, `deployment`
  and `"*"`. `home` is the deployment's own org, whose agents a binding in `deployment` names.
  """
  @spec read(term(), term(), [String.t()], String.t() | nil) :: {:ok, t()} | {:error, String.t()}
  def read(roles, bindings, orgs, home \\ nil) do
    with {:ok, roles} <- roles(roles),
         :ok <- reserve(roles),
         roles =
           @built_in
           |> Map.merge(roles)
           |> Map.put(@admin, [@everything]),
         {:ok, bindings} <- bindings(bindings, roles, orgs) do
      admin = %{org: "*", role: @admin, subjects: ["user:" <> @admin]}
      {:ok, %{roles: roles, bindings: [admin | bindings], home: home}}
    end
  end

  @doc """
  Returns the `users`, such as `acme/@ana`, that no binding reaches by name or by one of the
  `:groups` that they're all in. They reach only what they own.
  """
  @spec list_unbound(t(), [String.t()], groups: [String.t()]) :: [String.t()]
  def list_unbound(%{bindings: bindings}, users, groups: groups) do
    bound = Enum.flat_map(bindings, & &1.subjects)
    shared = Enum.map(groups, &("group:" <> &1))

    Enum.reject(users, fn user ->
      Enum.any?(["user:" <> user | shared], &(&1 in bound))
    end)
  end

  @doc false
  @spec subject(term()) :: {:ok, String.t()} | {:error, String.t()}
  def subject("user:" <> id = subject) do
    if id == @admin or Owners.user?(id),
      do: {:ok, subject},
      else: reject_subject(subject)
  end

  def subject("group:" <> name = subject) when name != "", do: {:ok, subject}

  def subject("agent:" <> _name = subject) do
    case AgentRecords.subject(subject) do
      {:ok, _name} -> {:ok, subject}
      :error -> reject_subject(subject)
    end
  end

  def subject(other), do: reject_subject(other)

  defp reject_subject(subject),
    do: {:error, "#{inspect(subject)} isn't user:ORG/@PERSON, group:NAME or agent:NAME"}

  defp reserve(roles) do
    if Map.has_key?(roles, @admin),
      do:
        {:error, "roles.#{@admin}: is the deployment admin's own role, so it can't be declared"},
      else: :ok
  end

  defp roles(roles) do
    with {:ok, roles} <- Options.each(roles, &role/2), do: {:ok, Map.new(roles)}
  end

  defp role(name, role) do
    path = "roles.#{name}"

    with {:ok, opts} <- Options.validate(role, @role, path),
         do: index_items(opts[:rules], "#{path}.rules", &rule/2)
  end

  defp rule(rule, path) do
    with {:ok, opts} <- Options.validate(rule, @rule, path),
         do: {:ok, %{verbs: opts[:verbs], kinds: opts[:kinds], names: opts[:names]}}
  end

  defp bindings(bindings, roles, orgs),
    do: index_items(bindings, "bindings", &binding(&1, &2, {roles, orgs}))

  defp binding(binding, path, {roles, orgs}) do
    with {:ok, opts} <- Options.validate(binding, @binding, path) do
      cond do
        not Map.has_key?(roles, opts[:role]) ->
          {:error, "#{path}.role: names #{opts[:role]}, which roles doesn't declare"}

        opts[:org] not in ["*", "deployment" | orgs] ->
          {:error, "#{path}.org: names #{opts[:org]}, which config.yaml doesn't declare"}

        opts[:org] == "*" and Enum.any?(opts[:subjects], &String.starts_with?(&1, "agent:")) ->
          {:error, "#{path}.subjects: names an agent, which is an org's; bind it in its org"}

        true ->
          {:ok, %{org: opts[:org], role: opts[:role], subjects: opts[:subjects]}}
      end
    end
  end

  defp index_items(items, path, read) do
    with {:ok, read} <-
           items
           |> Enum.with_index()
           |> Options.each(fn item, index -> read.(item, "#{path}.#{index}") end),
         do: {:ok, Enum.map(read, &elem(&1, 1))}
  end
end
