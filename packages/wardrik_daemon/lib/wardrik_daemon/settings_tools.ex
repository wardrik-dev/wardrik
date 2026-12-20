defmodule WardrikDaemon.SettingsTools do
  @moduledoc """
  The `settings` tools: an agent reads the daemon's MCP servers, notify targets, OAuth apps,
  computers, APIs, channels and secret names, and proposes new or changed ones.

      tools: [settings]

  | Tool | What it does |
  | --- | --- |
  | `settings_list` | Lists an owner's servers, notify targets, OAuth apps, computers, APIs, channels or secrets, never a secret's value. |
  | `server_save`, `notify_target_save`, `oauth_app_save`, `computer_save`, `api_save`, `channel_save` | Adds one, or replaces the one with the same name. It asks a person unless the policy allows it. |
  | `config_read` | Reads the deployment's settings, such as limits, model endpoints, the defaults for agents, orgs, shared workspaces and `media`. |
  | `config_save` | Saves the deployment's settings in place of those saved before. It asks a person unless the policy allows it. |
  | `secret_request` | Answers where a person seals a secret: the dashboard's Secrets page, and the `wardrik vault put` command. |

    * Each acts for the agent's principal, with actor `{:agent, id}`, and is checked as the HTTP
      API checks it. See `WardrikDaemon.Settings`.
    * The owner is the agent's principal unless the call names another.
    * `config_read` and `config_save` need a role on the deployment, with the verbs `read` and `save`
      on `deployment`.
    * An agent never sees or sets a secret's value. A person seals it.
    * The tools are the group `settings`, which the agent opens when it needs them. See
      `Wardrik.ToolGroups`.
    * Removing one is a person's job, in the dashboard or with the CLI.
  """

  @behaviour Wardrik.Capability

  alias Wardrik.Error
  alias Wardrik.Tool
  alias WardrikDaemon.Allowed
  alias WardrikDaemon.Config
  alias WardrikDaemon.Operations
  alias WardrikDaemon.Owners
  alias WardrikDaemon.Settings

  @group Tool.Group.new("settings",
           summary:
             "Read and save MCP servers, notify targets, OAuth apps, computers, APIs, channels and the deployment's settings, and ask a person to seal a secret."
         )

  @saves [
    {"server_save", "servers",
     "Add an MCP server that agents can use, or replace the owner's server with the same name. One that authenticates with a token needs it sealed first: call secret_request with purpose header, and save the server once settings_list shows the secret."},
    {"notify_target_save", "notify_targets",
     "Add a notify target, or replace the owner's target with the same name. A notify target is a webhook that gets a notice when an agent parks, fails or finishes. Notices are signed only when secret names a secret sealed for signing_secret."},
    {"oauth_app_save", "oauth_apps",
     "Add an OAuth app, such as Google or GitHub, that people connect their accounts with, or replace the owner's app with the same name."},
    {"computer_save", "computers",
     "Save a computer that agents work in, to run commands, write code and serve apps, or replace the owner's computer with the same name. To give it to an agent, add its name to the agent's tools. Computers need a Sprites access token: if the deployment has none, call secret_request with name SPRITES_TOKEN, purpose api_key and owner deployment. Seal each key that secrets names first, with purpose api_key."},
    {"api_save", "apis",
     "Save an HTTP API that agents call, from the URL of its OpenAPI or Discovery description, or replace the owner's API with the same name. Each of its operations becomes a tool, named after the API. To give it to an agent, add its name to the agent's tools. Use only to offer the operations the agent needs. Seal each key that auth or headers names first, with purpose api_key."},
    {"channel_save", "channels",
     "Save a chat app, such as a Slack app, that people reach agents through, or replace the owner's app with the same name. Its owner is an org, for that org's agents, or deployment, for every org's. It starts at once. To make it available to an agent, add its name to the agent's channels. token, signing_secret, app_token and client_secret name secrets the owner holds: call secret_request for each one first, with purpose api_key for token and app_token, signing_secret for signing_secret, and client_secret for client_secret."}
  ]

  @purposes WardrikProtocol.schema("secret_input")["properties"]["purpose"]["enum"]

  @owner %{
    "type" => "string",
    "description" =>
      "Whose it is: an org, a person as ORG/@NAME, or deployment. Your own owner unless set."
  }

  @impl Wardrik.Capability
  def tools(%Wardrik.Context{agent_id: id, principal: principal}, opts) do
    me = %{daemon: Keyword.fetch!(opts, :daemon), id: id, principal: principal}

    [list(me), request(me), read_config(me), save_config(me)] ++
      for {name, kind, about} <- @saves, do: save(me, name, kind, about)
  end

  defp list(me) do
    Tool.new!(
      name: "settings_list",
      group: @group,
      description:
        "List an owner's MCP servers, notify targets, OAuth apps, computers, APIs, channels or secrets. Secrets are listed by name and purpose, never by value.",
      schema: %{
        "type" => "object",
        "required" => ["kind"],
        "properties" => %{
          "kind" => %{"enum" => Settings.kinds() ++ ["secrets"]},
          "owner" => @owner
        }
      },
      run: fn args, _context ->
        run(me, args, fn operations, owner -> handle_list(operations, args["kind"], owner) end)
      end,
      annotations: [read_only: true, idempotent: true]
    )
  end

  defp save(me, name, kind, about) do
    input = Settings.input(kind)

    Tool.new!(
      name: name,
      group: @group,
      description: about <> " " <> (input["description"] || ""),
      schema: put_in(input, ["properties", "owner"], @owner),
      run: fn args, _context ->
        input = Map.delete(args, "owner")
        run(me, args, fn operations, owner -> Settings.put(operations, kind, owner, input) end)
      end,
      annotations: [gated: true]
    )
  end

  defp read_config(me) do
    Tool.new!(
      name: "config_read",
      group: @group,
      description:
        "Read the deployment's settings: how much each node takes on, timeouts, model endpoints and limits, the defaults for agents, where computers run, media, where the images and videos that agents share are kept, events, where agents' events are posted, orgs, what each org's agents get, and workspace.shared, which agents' workspaces others mount. saved holds the settings you can change with config_save. config holds those that config.yaml sets, which win.",
      schema: %{"type" => "object", "properties" => %{}},
      run: fn args, _context ->
        run(me, args, fn operations, _owner -> read_saved(operations) end)
      end,
      annotations: [read_only: true, idempotent: true]
    )
  end

  defp read_saved(operations) do
    with {:ok, settings} <- Operations.run(operations, "config.read", %{}),
         do: {:ok, Map.delete(settings, "schema")}
  end

  defp save_config(me) do
    Tool.new!(
      name: "config_save",
      group: @group,
      description:
        "Save the deployment's settings in place of those saved before. Call config_read first, change its saved settings, and send all of them: a setting you leave out is removed. Wardrik then restarts, which takes a few seconds. Keys never go in settings. media needs the deployment's secret MEDIA_TOKEN for a service, or MEDIA_ACCESS_KEY_ID and MEDIA_SECRET_ACCESS_KEY for a bucket: call secret_request for each, with purpose api_key and owner deployment. events needs the deployment's secret EVENTS_SECRET, which signs each request: call secret_request with purpose signing_secret and owner deployment.",
      schema: Operations.get("config.save").input,
      run: fn args, _context ->
        run(me, args, fn operations, _owner -> save_settings(operations, args) end)
      end,
      annotations: [gated: true, idempotent: true]
    )
  end

  defp save_settings(operations, settings) do
    with {:ok, saved} <- Operations.run(operations, "config.save", settings),
         do: {:ok, Map.delete(saved, "schema")}
  end

  defp request(me) do
    Tool.new!(
      name: "secret_request",
      group: @group,
      description:
        "Answer where a person seals a secret, such as an API key: a link to the dashboard's Secrets page and the command to run. Give both to the person. You never see or set the value.",
      schema: %{
        "type" => "object",
        "required" => ["name", "purpose"],
        "properties" => %{
          "name" => %{"type" => "string", "description" => "The secret's name, as GITHUB_TOKEN"},
          "purpose" => %{
            "enum" => @purposes,
            "description" =>
              "What it's read for, and only that: header for an MCP server's token, api_key for a model's or a tool's key such as BRAVE_API_KEY or SPRITES_TOKEN, client_secret for an OAuth app, signing_secret for signing notices or webhooks."
          },
          "owner" => @owner
        }
      },
      run: fn args, _context ->
        run(me, args, fn operations, owner -> where(operations, owner, args) end)
      end,
      annotations: [read_only: true, idempotent: true]
    )
  end

  defp run(%{principal: nil, id: id}, _args, _fun),
    do: {:error, "#{id} acts for no one, so it can't reach the settings."}

  defp run(me, args, fun) do
    scope = Wardrik.as(me.daemon.wardrik, me.principal, actor: {:agent, me.id})
    operations = Operations.new(me.daemon, scope)

    case fun.(operations, args["owner"] || me.principal.id) do
      {:ok, answer} -> {:ok, answer}
      {:error, %Error{message: message}} -> {:error, message}
    end
  end

  defp handle_list(%Operations{scope: scope}, "secrets", owner),
    do: Wardrik.run(scope, "secrets.list", %{"owner" => owner})

  defp handle_list(operations, kind, owner) do
    with {:ok, items} <- Settings.list(operations, kind, owner), do: {:ok, %{kind => items}}
  end

  # The agent can't seal a secret, so it hands a person the page and the command.
  defp where(%Operations{daemon: daemon, scope: scope}, owner, %{
         "name" => name,
         "purpose" => purpose
       }) do
    with :ok <- Allowed.check_owned(daemon, scope, owner, {"secret.read", :secret}) do
      {:ok,
       %{}
       |> put("url", page(daemon, owner))
       |> put("command", command(daemon.config, owner, name, purpose))}
    end
  end

  defp page(%{web: nil}, _owner), do: nil

  defp page(%{config: config}, owner) do
    base =
      config
      |> Config.base_url()
      |> String.trim_trailing("/")

    base <> "/web/secrets?" <> URI.encode_query(%{"owner" => owner})
  end

  defp command(config, owner, name, purpose) do
    case flag(config, owner) do
      nil -> nil
      flag -> String.trim("wardrik vault put #{name} --for #{purpose} #{flag}")
    end
  end

  defp flag(_config, "deployment"), do: ""

  # --user names a person of the deployment's own org; others have no flag, only the page.
  defp flag(%Config{org: org}, owner) do
    case {Owners.org(owner), Owners.person(owner)} do
      {^org, person} when is_binary(person) -> "--user " <> person
      {org, nil} -> "--org " <> org
      _other_org -> nil
    end
  end

  defp put(map, _key, nil), do: map
  defp put(map, key, value), do: Map.put(map, key, value)
end
