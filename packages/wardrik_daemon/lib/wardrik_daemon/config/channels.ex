defmodule WardrikDaemon.Config.Channels do
  @moduledoc """
  Reads `config.yaml`'s `channels`: the chat apps agents are reached through.

      channels:
        slack:
          type: slack
          token: ${SLACK_BOT_TOKEN}
          app_token: ${SLACK_APP_TOKEN}
          domains: {acme.com: acme}

    * The name is lower-case letters, digits and `-`. `shell`, `ssh`, `terminal` and `oauth` are taken.
    * `type` is required: `slack`, `discord` or `telegram`.
    * It takes `Wardrik.Chat`'s options and those of its type's adapter, `WardrikSlack`,
      `WardrikDiscord` or `WardrikTelegram`, except `owner`, `installations` and `identities`.
    * `domains` maps email domains to orgs, and `members` member IDs to users. `member_groups`
      names the groups that those people are in. `joining` is what a member who is neither is told. See
      `WardrikDaemon.ChannelMembers`.
    * `prompts` lists the prompts suggested when a member starts a conversation with the app.
      Wardrik's own unless set.
    * `direct` names the agent that answers direct messages, or with `per: member` the agent each
      member's own is made from. See `WardrikDaemon.Direct` and `WardrikDaemon.Direct.Members`.
    * Without `token`, a token per workspace is kept in the vault.
    * A channel serves the deployment's org unless `orgs` says otherwise.
  """

  alias WardrikDaemon.Config.Options

  @types %{"slack" => WardrikSlack, "discord" => WardrikDiscord, "telegram" => WardrikTelegram}
  @managed [:owner, :installations, :identities, :agents, :prompts]

  @members [
    members: [
      type: {:map, :string, {:custom, WardrikDaemon.ChannelMembers, :user, []}},
      default: %{},
      doc: "The daemon user each chat member acts as, by member ID."
    ],
    domains: [
      type:
        {:map, {:custom, WardrikDaemon.ChannelMembers, :domain, []},
         {:custom, WardrikDaemon.ChannelMembers, :org, []}},
      default: %{},
      doc:
        "The org each email domain's members are users in. For example, `ana@acme.com` is `acme/@ana`."
    ],
    member_groups: [
      type: {:list, :string},
      default: [],
      doc:
        "The groups that every mapped member is in, for bindings to match. For example, `[team]` gives each member the roles of `group:team`."
    ],
    joining: [
      type: :string,
      doc:
        "What a chat member who isn't mapped to a user is told, such as where to link their account. To ask an admin unless set."
    ],
    prompts: [
      type: {:list, :string},
      doc:
        "The prompts suggested when a member starts a conversation with the app. Wardrik's own unless set."
    ],
    direct: [
      type: {:custom, __MODULE__, :parse_direct, []},
      doc:
        "The agent, by name, that answers direct messages, or `{agent: NAME, per: member}` for an agent per member. None unless set."
    ]
  ]

  @doc """
  Returns the channels `section` names, in the shape that Wardrik's `:channels` option takes,
  serving `org`'s agents.
  """
  @spec read(map(), String.t()) :: {:ok, keyword()} | {:error, String.t()}
  def read(section, org) do
    Options.load_modules([Req.Steps])
    Options.each(section, &channel(&1, &2, org))
  end

  @doc """
  Reads one channel, `{name, channel}`, serving `org`'s agents, or every org's for `"*"`. `read/2`
  reads each channel with this function.
  """
  @spec read_channel({String.t(), map()}, String.t()) ::
          {:ok, {module(), keyword()}} | {:error, String.t()}
  def read_channel({name, channel}, org), do: channel(name, channel, org)

  @doc "Returns the kind of channel that `adapter` runs, by its `type` name."
  @spec type(module()) :: String.t()
  def type(adapter) do
    {type, ^adapter} = Enum.find(@types, &match?({_type, ^adapter}, &1))
    type
  end

  defp channel(name, %{"type" => type} = channel, org) do
    path = "channels.#{name}"

    with :ok <- validate_name(name, path),
         {:ok, adapter} <- resolve_type(type, path),
         {:ok, opts} <-
           channel
           |> Map.delete("type")
           |> Options.validate(schema(adapter), path) do
      {members, opts} = Keyword.split(opts, Keyword.keys(@members))

      found = Keyword.take(members, [:members, :domains, :member_groups, :joining])
      identities = {WardrikDaemon.ChannelMembers, found}

      {:ok,
       {adapter,
        build_installations(opts) ++
          [owner: org, identities: identities] ++
          place_direct(members[:direct]) ++ place_prompts(members[:prompts]) ++ opts}}
    end
  end

  defp channel(name, _channel, _org),
    do: {:error, "channels.#{name}.type: is the kind of channel: slack, discord or telegram"}

  defp schema(adapter),
    do:
      Options.public(Wardrik.Chat.Channel.schema(), @managed) ++
        Options.public(adapter.schema(), @managed) ++ @members

  @doc false
  @spec parse_direct(term()) :: {:ok, {module(), keyword()}} | {:error, String.t()}
  def parse_direct(%{"agent" => name, "per" => "member"} = direct) when map_size(direct) == 2,
    do: answer_with(WardrikDaemon.Direct.Members, name)

  def parse_direct(name) when is_binary(name), do: answer_with(WardrikDaemon.Direct, name)

  def parse_direct(_other),
    do: {:error, "is an agent's name, or {agent: NAME, per: member} for an agent per member"}

  defp answer_with(module, name) do
    if WardrikDaemon.AgentRecords.name?(name),
      do: {:ok, {module, name: name}},
      else: {:error, "is an agent's name: letters, digits, _, . and -, at most 64"}
  end

  defp place_prompts(nil), do: []
  defp place_prompts(prompts), do: [prompts: {Wardrik.Chat.Prompts.Fixed, prompts: prompts}]

  defp place_direct(nil), do: []
  defp place_direct(direct), do: [agents: direct]

  defp build_installations(opts) do
    if is_binary(opts[:token]), do: [], else: [installations: :stored]
  end

  defp validate_name(name, path) do
    if Regex.match?(~r/\A[a-z][a-z0-9-]*\z/, name) and name not in ~w(shell ssh terminal oauth),
      do: :ok,
      else:
        {:error,
         "#{path}: isn't a channel's name: lower-case letters, digits and -, starting with a letter"}
  end

  defp resolve_type(type, path) do
    case Map.fetch(@types, type) do
      {:ok, adapter} -> {:ok, adapter}
      :error -> {:error, "#{path}.type: is the kind of channel: slack, discord or telegram"}
    end
  end
end
