defmodule WardrikDaemon.ConfigTest do
  use ExUnit.Case, async: true

  import WardrikDaemon.Test

  alias WardrikDaemon.Cluster
  alias WardrikDaemon.Config
  alias WardrikDaemon.Config.Runners
  alias WardrikDaemon.Dirs

  setup context, do: dirs(context)

  defp read(context, text, env \\ %{}) do
    write(context, "config.yaml", text)
    dirs = Dirs.new(context.env)
    Config.read(dirs, Map.merge(context.env, env))
  end

  test "reads as the defaults where there's no config.yaml", %{env: env} do
    dirs = Dirs.new(env)

    assert {:ok, %Config{org: "default", http: http, mcp: [], channels: []}} =
             Config.read(dirs, env)

    assert {http[:port], http[:ip]} == {4747, {127, 0, 0, 1}}
  end

  test "reads what agents reach, with ${NAME} from the environment", context do
    yaml = """
    org: acme
    base_url: https://agents.acme.test/
    defaults: {model: anthropic:claude-haiku-4-5}
    http: {port: 4000, ip: 0.0.0.0}
    vault: {keys: ["${KEY}"]}
    mcp:
      github:
        url: https://api.githubcopilot.com/mcp/
        credential: github
        only: [list_commits]
        timeout: 30
      notes:
        command: npx
        args: [-y, notes]
    oauth:
      providers:
        github: {issuer: https://github.com/login/oauth, client_id: "${GITHUB_CLIENT_ID}", scopes: [repo], flow: device}
    channels:
      slack: {type: slack, token: xoxb-1, app_token: xapp-1, members: {U1: user:acme/@maria}}
      ops: {type: slack, signing_secret: s, client_id: "1.2", client_secret: c, domains: {Acme.com: acme}, prompts: [Plan my week]}
    brave: {api_key: "${KEY}"}
    models:
      prices:
        zai_coding_plan:glm-5.1: {priced_as: zai:glm-5.1, markup: 0.1}
        openrouter:x: {input: 0.6, output: 2.2}
      options: {temperature: 0.2, reasoning_effort: low, base_url: "https://llm.acme.test"}
      endpoints:
        local: {model: zai:glm-5.1, base_url: "http://localhost:9931/v1"}
        proxy: {model: zai:glm-5.1, base_url: "https://proxy.acme.test/v1", key: PROXY_KEY}
      gateway:
        fallbacks: {anthropic:claude-haiku-4-5: [zai:glm-5.1], proxy: [local]}
        max_concurrency: {anthropic:claude-haiku-4-5: 20, local: 2}
        limits: {anthropic: {requests_per_minute: 4000}}
        breaker: {failures: 3, open_for: 60}
        wait: 900
    ssh: {}
    """

    assert {:ok, config} = read(context, yaml, %{"KEY" => "k3y", "GITHUB_CLIENT_ID" => "Iv1"})

    assert %Config{org: "acme", http: http, keys: ["k3y"], defaults: %{"model" => _model}} =
             config

    assert http[:port] == 4000

    assert Config.url(config) == "http://127.0.0.1:4000"
    assert Config.base_url(config) == "https://agents.acme.test"
    assert Config.chat_url(config) == "https://agents.acme.test/web/chat"
    assert Config.chat_url(%{config | web: [enabled: false]}) == nil

    assert [
             {"github",
              [
                transport:
                  {:streamable_http, url: "https://api.githubcopilot.com/mcp/", headers: %{}}
              ] ++ github},
             {"notes", [transport: {:stdio, command: "npx", args: ["-y", "notes"], env: %{}}]}
           ] = config.mcp

    assert github == [
             credential_name: "deployment:github",
             only: ["list_commits"],
             timeout: 30_000
           ]

    assert [{"github", provider}] = config.oauth[:providers]
    assert provider[:flow] == :device
    assert provider[:client_id] == "Iv1"

    assert [{"ops", {WardrikSlack, ops}}, {"slack", {WardrikSlack, slack}}] =
             Enum.sort(config.channels)

    assert slack == [
             owner: "acme",
             identities:
               {WardrikDaemon.ChannelMembers,
                [member_groups: [], domains: %{}, members: %{"U1" => "acme/@maria"}]},
             req_options: [],
             reasoning: true,
             app_token: "xapp-1",
             token: "xoxb-1"
           ]

    assert ops[:installations] == :stored
    assert ops[:prompts] == {Wardrik.Chat.Prompts.Fixed, prompts: ["Plan my week"]}
    refute Keyword.has_key?(slack, :prompts)

    assert {WardrikDaemon.ChannelMembers, identities} = ops[:identities]
    assert identities[:domains] == %{"acme.com" => "acme"}

    assert config.brave == "k3y"

    assert config.prices == %{
             "zai_coding_plan:glm-5.1" => [markup: 0.1, priced_as: "zai:glm-5.1"],
             "openrouter:x" => [input: 0.6, output: 2.2]
           }

    assert config.endpoints == %{
             "local" => [base_url: "http://localhost:9931/v1", model: "zai:glm-5.1"],
             "proxy" => [
               base_url: "https://proxy.acme.test/v1",
               key: "PROXY_KEY",
               model: "zai:glm-5.1"
             ]
           }

    assert Enum.sort(config.model_options) == [
             base_url: "https://llm.acme.test",
             reasoning_effort: :low,
             temperature: 0.2
           ]

    assert Enum.sort(config.gateway) == [
             breaker: [failures: 3, open_for: 60_000],
             endpoints: ["local", "proxy"],
             fallbacks: %{"anthropic:claude-haiku-4-5" => ["zai:glm-5.1"], "proxy" => ["local"]},
             limits: %{"anthropic" => [requests_per_minute: 4000]},
             max_concurrency: %{"anthropic:claude-haiku-4-5" => 20, "local" => 2},
             wait: 900_000
           ]

    assert config.warnings == ["ssh isn't supported here yet, so it's passed over"]
    assert config.deployment_keys
    assert config.oauth[:page] == "https://agents.acme.test/oauth"
  end

  test "turns sign-ins on with a base_url, even without oauth", context do
    assert {:ok, %Config{oauth: nil}} = read(context, "org: acme\n")

    assert {:ok, %Config{oauth: oauth}} =
             read(context, "base_url: https://agents.acme.test\n")

    assert oauth[:page] == "https://agents.acme.test/oauth"
    assert oauth[:providers] == []
  end

  test "reads where everything is kept, from the environment alone", context do
    write(context, "config.yaml", "storage: {postgres: {url: \"${DATABASE}\"}}\n")
    env = Map.put(context.env, "DATABASE", "postgres://u:p@db/wardrik")
    dirs = Dirs.new(env)

    assert {:ok, %{storage: {:postgres, "postgres://u:p@db/wardrik"}}} =
             Config.bootstrap(dirs, env)

    assert {:ok, %Config{storage: {:postgres, _url}}} = Config.read(dirs, env)

    assert {:ok, %Config{storage: nil}} = read(context, "org: acme\n")
    assert {:error, why} = read(context, "storage: {s3: {bucket: b}}\n")
    assert why =~ "storage.s3: required :endpoint option not found"
    assert {:error, why} = read(context, "storage: {}\n")
    assert why =~ "storage: give one of postgres and s3"
    assert {:error, why} = read(context, "storage: {postgres: {url: mysql://x}}\n")
    assert why =~ "storage.postgres: invalid value for :url option: is a postgres:// URL"
  end

  test "reads an S3 bucket to keep everything in, with its keys from the environment", context do
    write(context, "config.yaml", """
    storage:
      s3:
        bucket: wardrik
        endpoint: https://fly.storage.tigris.dev
        region: auto
        access_key_id: ${S3_KEY}
        secret_access_key: ${S3_SECRET}
        headers: {x-tigris-consistent: "true"}
    """)

    env = Map.merge(context.env, %{"S3_KEY" => "id", "S3_SECRET" => "secret"})

    dirs = Dirs.new(env)
    assert {:ok, %{storage: {:s3, s3}}} = Config.bootstrap(dirs, env)

    assert Enum.sort(s3) == [
             access_key_id: "id",
             bucket: "wardrik",
             endpoint: "https://fly.storage.tigris.dev",
             headers: [{"x-tigris-consistent", "true"}],
             region: "auto",
             secret_access_key: "secret"
           ]
  end

  test "reads the cluster, from the environment alone", context do
    write(context, "config.yaml", "cluster: {nodes: [a, \"${OTHER}\", wardrik@box1.lan]}\n")
    env = Map.put(context.env, "OTHER", "b")

    dirs = Dirs.new(env)
    assert {:ok, %{cluster: cluster}} = Config.bootstrap(dirs, env)

    assert %Cluster{nodes: [:wardrik_a@localhost, :wardrik_b@localhost, :"wardrik@box1.lan"]} =
             cluster

    assert cluster.size == 3

    assert {:ok, %Config{cluster: %Cluster{dns: "wardrik.internal", size: 3, nodes: []}}} =
             read(context, "cluster: {dns: wardrik.internal, size: 3}\n")

    assert {:ok, %Config{cluster: nil}} = read(context, "org: acme\n")

    for {yaml, why} <- [
          {"cluster: {}", "cluster: holds nodes, or dns and size"},
          {"cluster: {nodes: [a, b], dns: x}", "cluster: holds nodes, or dns and size"},
          {"cluster: {dns: x}", "cluster.size: is required with dns"},
          {"cluster: {nodes: [a, b], size: 3}", "cluster.size: is the number of nodes, 2"},
          {"cluster: {nodes: [a.b]}", "cluster.nodes: a.b isn't a node"},
          {"cluster: {size: 0, dns: x}", "cluster: invalid value for :size option"}
        ] do
      assert {:error, error} = read(context, yaml <> "\n")
      assert error =~ why
    end
  end

  test "listens where WARDRIK_HTTP_IP says, unless config.yaml says", context do
    env = Map.put(context.env, "WARDRIK_HTTP_IP", "0.0.0.0")
    dirs = Dirs.new(env)

    assert {:ok, %{ip: {0, 0, 0, 0}, port: 4747}} = Config.bootstrap(dirs, env)
    assert {:ok, %Config{http: http}} = Config.read(dirs, env)
    assert http[:ip] == {0, 0, 0, 0}

    assert {:ok, %Config{http: http}} = read(context, "http: {port: 4000}\n", env)
    assert {http[:ip], http[:port]} == {{0, 0, 0, 0}, 4000}

    assert {:ok, %Config{http: http}} = read(context, "http: {ip: 10.0.0.1}\n", env)
    assert http[:ip] == {10, 0, 0, 1}
  end

  test "reaches an API that listens on every address on the loopback address, IPv4 or IPv6",
       context do
    for {ip, url} <- [
          {"0.0.0.0", "http://127.0.0.1:4000"},
          {"::", "http://[::1]:4000"},
          {"fd00::1", "http://[fd00::1]:4000"},
          {"10.0.0.1", "http://10.0.0.1:4000"}
        ] do
      assert {:ok, config} = read(context, ~s(http: {port: 4000, ip: "#{ip}"}\n))
      assert Config.url(config) == url
    end
  end

  test "reads notify's targets", context do
    yaml = """
    org: acme
    channels:
      slack: {type: slack, token: xoxb-1, app_token: xapp-1}
    notify:
      retries: {attempts: 5, max_wait: 20000}
      targets:
        ops: {channel: slack, room: "#ops"}
        lead: {agent: assistant}
        reports: {agent: assistant, conversation: reports}
        audit:
          webhook:
            url: https://hooks.example.com/wardrik
            secret: "${SECRET}"
            req_options: {retry: false}
    """

    assert {:ok, config} = read(context, yaml, %{"SECRET" => "shh"})

    assert Enum.sort(config.notify[:targets]) == [
             {"audit",
              {Wardrik.Notify.Webhook,
               req_options: [retry: false],
               secret: "shh",
               url: "https://hooks.example.com/wardrik"}},
             {"lead", {WardrikDaemon.NotifyAgent, name: "assistant"}},
             {"ops", {Wardrik.Notify.Room, channel: "slack", room: "#ops"}},
             {"reports", {WardrikDaemon.NotifyAgent, conversation: "reports", name: "assistant"}}
           ]

    assert config.notify[:retries] == [attempts: 5, max_wait: 20_000]
  end

  test "refuses a notify target that doesn't read", context do
    for {target, why} <- [
          {~s({channel: teams, room: "#ops"}),
           "notify.targets.ops.channel: names none of channels"},
          {~s({channel: slack, room: "#ops", to: x}),
           "notify.targets.ops: unknown options [:to], valid options are: [:channel, :room]"},
          {~s({channel: slack, room: "#ops", approvers: [maria]}),
           "notify.targets.ops: unknown options [:approvers]"},
          {~s({webhook: {url: x, method: put}}),
           "notify.targets.ops.webhook: unknown options [:method], valid options are: [:url, :secret, :req_options]"},
          {~s({agent: assistant, room: x}), "notify.targets.ops: is a room"},
          {~s({agent: 1}), "notify.targets.ops.agent: invalid value for :name option"},
          {~s({email: x}), "notify.targets.ops: is a room"},
          {"1", "notify.targets.ops: is a room"}
        ] do
      yaml = "channels: {slack: {type: slack, token: x}}\nnotify: {targets: {ops: #{target}}}\n"
      assert {:error, message} = read(context, yaml)
      assert message =~ why
    end

    for {notify, why} <- [
          {~s({targets: {"a:b": {email: x}}}), "isn't a target's name"},
          {"{targets: [x]}", "notify.targets: is a target for each name"},
          {"[x]", "invalid value for :notify option: expected map"},
          {"{ops: {webhook: {url: x}}}", "notify.ops: is a target, which goes in notify.targets"},
          {"{retries: {zzz_tries: 2}}", "notify.retries.zzz_tries: isn't an option"},
          {"{zzz_retries: 2}", "notify.zzz_retries: isn't an option"},
          {"{retries: 2}", "notify: invalid value for :retries option"}
        ] do
      assert {:error, message} = read(context, "notify: #{notify}\n")
      assert message =~ why, "#{notify} said #{message}"
    end
  end

  test "reads a server whose credential gives its url", context do
    assert {:ok, config} =
             read(context, """
             mcp:
               mail: {credential: mail, headers: {x-app: wardrik}}
             """)

    assert [{"mail", mail}] = config.mcp
    assert mail[:transport] == {:streamable_http, headers: %{"x-app" => "wardrik"}}
    assert mail[:credential_name] == "mail"
  end

  test "reads which tools a server gates, whom it trusts, and whether workers are trusted",
       context do
    assert {:ok, config} =
             read(context, """
             mcp:
               github: {url: "https://api.githubcopilot.com/mcp/", gated: [create_*], trusted: true}
             http: {trusted_workers: true}
             """)

    assert [{"github", github}] = config.mcp
    assert github[:gated] == ["create_*"]
    assert github[:trusted] == true
    assert config.http[:trusted_workers]
  end

  test "reads roles and bindings, with the admin's", context do
    yaml = """
    org: payments
    orgs: {growth: {}}
    roles:
      reader: {rules: [{verbs: [read, events], kinds: [agent]}, {verbs: [read], kinds: [secret, ceiling]}]}
      triager: {rules: [{verbs: [ask], kinds: [agent], names: [triage]}]}
    bindings:
      - {org: payments, role: operator, subjects: [user:payments/@ana, group:payments-eng]}
      - {org: growth, role: triager, subjects: [agent:helper]}
    """

    assert {:ok, %Config{access: %{roles: roles, bindings: bindings}}} = read(context, yaml)

    assert roles["reader"] == [
             %{verbs: ["read", "events"], kinds: ["agent"], names: nil},
             %{verbs: ["read"], kinds: ["secret", "ceiling"], names: nil}
           ]

    assert roles["triager"] == [%{verbs: ["ask"], kinds: ["agent"], names: ["triage"]}]
    assert roles["operator"] == [%{verbs: ["*"], kinds: ["*"], names: nil}]
    assert roles["admin"] == [%{verbs: ["*"], kinds: ["*"], names: nil}]

    assert bindings == [
             %{org: "*", role: "admin", subjects: ["user:admin"]},
             %{
               org: "payments",
               role: "operator",
               subjects: ["user:payments/@ana", "group:payments-eng"]
             },
             %{org: "growth", role: "triager", subjects: ["agent:helper"]}
           ]
  end

  test "builds in the roles init binds the assistant to, which roles may replace", context do
    yaml = """
    org: acme
    bindings:
      - {org: acme, role: workers, subjects: [agent:assistant]}
      - {org: deployment, role: maintainer, subjects: [agent:assistant]}
    """

    assert {:ok, %Config{access: %{roles: roles}}} = read(context, yaml)
    assert %{verbs: verbs, kinds: ["agent"]} = hd(roles["workers"])
    assert "forget" in verbs
    assert %{verbs: deployment, kinds: ["deployment"]} = hd(roles["maintainer"])
    assert "reload" in deployment

    narrowed = yaml <> "roles:\n  workers: {rules: [{verbs: [read], kinds: [agent]}]}\n"
    assert {:ok, %Config{access: %{roles: roles}}} = read(context, narrowed)
    assert roles["workers"] == [%{verbs: ["read"], kinds: ["agent"], names: nil}]
  end

  test "keeps the admin's role its own, whatever roles declares", context do
    narrowed = """
    roles:
      operator: {rules: [{verbs: [read], kinds: [agent]}]}
    """

    assert {:ok, %Config{access: %{roles: roles, bindings: [admin | _rest]}}} =
             read(context, narrowed)

    assert roles["operator"] == [%{verbs: ["read"], kinds: ["agent"], names: nil}]
    assert admin == %{org: "*", role: "admin", subjects: ["user:admin"]}
    assert roles["admin"] == [%{verbs: ["*"], kinds: ["*"], names: nil}]

    assert {:error, message} =
             read(context, "roles: {admin: {rules: [{verbs: [read], kinds: [agent]}]}}")

    assert message =~ "roles.admin: is the deployment admin's own role"
  end

  test "reads coding agents and the checkouts they work in", context do
    assert {:ok, config} =
             read(
               context,
               """
               harnesses:
                 claude:
                   command: claude-agent-acp
                   env: {ANTHROPIC_API_KEY: "${KEY}"}
                   meta: {claudeCode: {options: {settingSources: []}}}
                   options: {mode: default}
                   context: [CLAUDE.md]
                   timeout: 1800
                   idle: 60
               checkouts:
                 core: ~/src/core
                 billing: {path: ~/src/billing, base: origin/main, fetch: true}
               """,
               %{"KEY" => "sk-1"}
             )

    assert [{"claude", claude}] = config.harnesses
    assert claude[:command] == "claude-agent-acp"
    assert claude[:env] == %{"ANTHROPIC_API_KEY" => "sk-1"}
    assert claude[:meta] == %{"claudeCode" => %{"options" => %{"settingSources" => []}}}
    assert claude[:options] == %{"mode" => "default"}
    assert claude[:timeout] == 1_800_000
    assert claude[:idle] == 60_000

    assert Map.new(config.checkouts) == %{
             "core" => [path: Path.expand("~/src/core"), base: "HEAD", fetch: false],
             "billing" => [path: Path.expand("~/src/billing"), base: "origin/main", fetch: true]
           }
  end

  test "reads computers, what they start as and the secrets their commands get", context do
    assert {:ok, config} =
             read(
               context,
               """
               oauth:
                 providers:
                   github: {issuer: https://github.com/login/oauth, client_id: x, flow: device}
               sprites: {token: "${SPRITES_TOKEN}", prefix: acme, registries: {ghcr.io: GHCR}}
               computers:
                 app:
                   image: node:24
                   setup: [npm install -g pnpm]
                   cpus: 4
                   network: [github.com]
                   secrets: {GH_TOKEN: {credential: github}, NPM_TOKEN: {key: NPM}}
                 open: {image: alpine, network: open}
               """,
               %{"SPRITES_TOKEN" => "t0k"}
             )

    assert {WardrikComputer.Sprites, sprites} = config.computers.adapter

    assert Map.new(sprites) == %{
             token: "t0k",
             prefix: "acme",
             registries: %{"ghcr.io" => "GHCR"}
           }

    assert config.computers.storage == nil
    computers = Map.new(config.computers.templates)
    app = computers["app"]
    assert app[:image] == "node:24"
    assert app[:setup] == ["npm install -g pnpm"]
    assert app[:cpus] == 4
    assert app[:network] == ["github.com"]
    assert computers["open"][:network] == :open

    assert %{"GH_TOKEN" => {:credential, github}, "NPM_TOKEN" => {:key, "NPM"}} = app[:secrets]

    assert github ==
             Wardrik.OAuth.Apps.reference(%{owner: Wardrik.Owned.deployment(), name: "github"})
  end

  test "runs computers on Kubernetes when kubernetes is set, with its own built-in linux",
       context do
    assert {:ok, config} =
             read(
               context,
               "kubernetes: {kubeconfig: /etc/kube.yaml, namespace: computers, pull_secrets: [ghcr]}\n"
             )

    assert {WardrikComputer.Kubernetes, kubernetes} = config.computers.adapter

    assert Map.new(kubernetes) == %{
             kubeconfig: "/etc/kube.yaml",
             namespace: "computers",
             pull_secrets: ["ghcr"],
             prefix: "wardrik"
           }

    assert [{"linux", linux}] = config.computers.templates
    assert linux[:image] =~ "mcr.microsoft.com/devcontainers/base"
  end

  test "has the built-in computer linux unless computers declares one of its own", context do
    assert {:ok, config} = read(context, "")
    assert [{"linux", linux}] = config.computers.templates
    assert linux[:image] =~ "ghcr.io/superfly/s2-default@sha256:"
    assert linux[:directory] == "/home/sprite/workspace"
    assert Enum.any?(linux[:setup], &(&1 =~ "playwright install --with-deps chromium"))
    assert linux[:secrets] == %{}

    assert {:ok, config} = read(context, "computers: {linux: {image: alpine}}")
    assert [{"linux", declared}] = config.computers.templates
    assert declared[:image] == "alpine"
  end

  test "reads runners, each on a computer or on this machine", context do
    computers = "computers: {app: {image: alpine}}\n"

    assert {:ok, config} =
             read(context, computers <> "runners: {app: {computer: app}, here: {local: true}}")

    assert config.computers.runners == [{"app", {:computer, "app"}}, {"here", :local}]

    assert [
             {"app", {WardrikComputer.Runner, name: :computers, template: "app"}},
             {"here", {Wardrik.Runner.Local, root: "/runs/here"}}
           ] = Runners.build(config.computers.runners, %{root: "/runs", computers: :computers})

    assert {:error, message} = read(context, "runners: {app: {computer: app}}")
    assert message =~ "runners.app: computers has no computer called app"

    assert {:error, message} =
             read(context, computers <> "runners: {x: {local: true, computer: app}}")

    assert message =~ "runners.x needs exactly one of computer: NAME"
  end

  test "reads events, with every stored event unless types names some", context do
    events = "events: {url: https://e.test, secret: s"
    assert {:ok, config} = read(context, events <> ", types: [wardrik.run.completed]}")

    assert Map.new(config.events) ==
             %{url: "https://e.test", secret: "s", types: ["wardrik.run.completed"]}

    assert {:ok, config} = read(context, events <> "}")
    assert "wardrik.agent.defined" in config.events[:types]
    refute "wardrik.message.delta" in config.events[:types]

    assert {:ok, config} = read(context, "events: {url: https://e.test}")
    refute Keyword.has_key?(config.events, :secret)
  end

  test "reads media, the bucket for what agents share", context do
    assert {:ok, config} =
             read(
               context,
               """
               media:
                 bucket: acme-media
                 endpoint: https://account.r2.example
                 access_key_id: id
                 secret_access_key: "${MEDIA_SECRET}"
                 public_url: https://media.acme.test
                 keep_days: 7
               """,
               %{"MEDIA_SECRET" => "s3cret"}
             )

    assert {WardrikComputer.Bucket, media} = config.computers.storage
    assert media[:secret_access_key] == "s3cret"
    assert media[:keep_days] == 7
    assert media[:prefix] == "wardrik-media"
  end

  test "reads media, the service that gives out upload links", context do
    yaml = "media: {url: https://media.acme.test/uploads, token: \"${MEDIA_TOKEN}\"}\n"
    assert {:ok, config} = read(context, yaml, %{"MEDIA_TOKEN" => "t0ken"})

    assert {WardrikComputer.MediaService, media} = config.computers.storage
    assert media[:url] == "https://media.acme.test/uploads"
    assert media[:token] == "t0ken"
  end

  test "reads media without its keys, and names the secrets that it needs", context do
    for {yaml, secrets} <- [
          {"{url: https://m.test}", ["MEDIA_TOKEN"]},
          {"{url: https://m.test, token: t}", []},
          {"{bucket: b, endpoint: https://s3.test, public_url: https://m.test}",
           ["MEDIA_ACCESS_KEY_ID", "MEDIA_SECRET_ACCESS_KEY"]}
        ] do
      assert {:ok, config} = read(context, "media: #{yaml}\n")
      assert Config.Media.list_secrets(config.computers.storage) == secrets
    end
  end

  test "signs an API's and a server's credential in with the provider of that name", context do
    assert {:ok, config} =
             read(context, """
             oauth:
               providers:
                 github: {issuer: https://github.com/login/oauth, client_id: x, flow: device}
             mcp:
               github: {url: https://api.githubcopilot.com/mcp/, credential: github}
               linear: {url: https://mcp.linear.app/mcp, credential: linear}
             rest:
               actions:
                 openapi: https://raw.example.test/github.json
                 base_url: https://api.github.com
                 schemes: {token: bearer, other: bearer}
                 auth: {token: {credential: github}, other: {credential: linear}}
                 headers: {x-key: {key: KEY}}
             """)

    servers = Map.new(config.mcp)
    assert servers["github"][:credential_name] == "deployment:github"
    assert servers["linear"][:credential_name] == "linear"

    assert [{"actions", %Config.Rest{options: opts}}] = config.rest

    assert opts[:auth] == %{
             "token" => {:credential, "deployment:github"},
             "other" => {:credential, "linear"}
           }

    assert opts[:headers] == %{"x-key" => {:key, "KEY"}}
  end

  test "reads HTTP APIs, with where each secret comes from", context do
    assert {:ok, config} =
             read(
               context,
               """
               rest:
                 ga4:
                   discovery: https://analyticsdata.googleapis.com/$discovery/rest?version=v1beta
                   base_url: https://analyticsdata.googleapis.com/
                   auth: {oauth2: {credential: google}}
                   headers: {x-goog-user-project: {key: PROJECT}, x-client: wardrik}
                   only: [properties_runReport]
                   read_only: [properties_runReport]
                   trusted: true
                   timeout: 10
                   max_result_bytes: 65536
                   max_schema_bytes: 8192
                   argument_headers: {login-customer-id: The manager account's ID.}
               orgs:
                 growth: {rest: [ga4]}
               """
             )

    assert [{"ga4", %Config.Rest{reader: :discovery, location: location, options: opts}}] =
             config.rest

    assert location == "https://analyticsdata.googleapis.com/$discovery/rest?version=v1beta"
    assert opts[:auth] == %{"oauth2" => {:credential, "google"}}

    assert opts[:headers] == %{
             "x-goog-user-project" => {:key, "PROJECT"},
             "x-client" => "wardrik"
           }

    assert opts[:only] == ["properties_runReport"]
    assert opts[:trusted]
    assert opts[:timeout] == 10_000
    assert opts[:max_result_bytes] == 65_536
    assert opts[:max_schema_bytes] == 8_192
    assert opts[:argument_headers] == %{"login-customer-id" => "The manager account's ID."}
    assert config.orgs["growth"].rest == ["ga4"]
  end

  test "reads an OpenAPI description, with schemes it doesn't name", context do
    assert {:ok, config} =
             read(
               context,
               """
               rest:
                 gh:
                   openapi: specs/github.yaml
                   base_url: https://api.github.com
                   schemes: {token: bearer, version: {header: X-GitHub-Api-Version}}
                   auth: {token: {credential: github}, version: {key: GH_VERSION}}
               """
             )

    assert [{"gh", %Config.Rest{reader: :openapi, location: "specs/github.yaml", options: opts}}] =
             config.rest

    assert opts[:schemes] == %{"token" => :bearer, "version" => {:header, "X-GitHub-Api-Version"}}
    assert opts[:auth]["token"] == {:credential, "github"}
  end

  test "says where a key doesn't read", context do
    refused = [
      {"nope: 1", "unknown options [:nope], valid options are: [:name, :org,"},
      {"org: 1", "invalid value for :org option: expected string"},
      {"deployment_keys: maybe", "invalid value for :deployment_keys option: expected boolean"},
      {"timezone: Mars/Olympus", "\"Mars/Olympus\" is not a time zone"},
      {"mcp: {a: {url: x, command: y}}", "mcp.a: has a url or a command, not both"},
      {"mcp: {a: {url: x, owner: acme}}", "mcp.a.owner: is the daemon's to set"},
      {"mcp: {a: {url: x, credential_name: x}}", "mcp.a.credential_name: is written credential"},
      {"mcp: {a: {url: x}}", "mcp.a: invalid value for :transport option"},
      {"mcp: {a: {url: https://x.test, gated: some}}", "mcp.a: expected :gated option to match"},
      {"mcp: {a: {url: https://x.test, trusted: yes please}}",
       "mcp.a: invalid value for :trusted option"},
      {"http: {trusted_workers: always}", "http: invalid value for :trusted_workers option"},
      {"mcp: {a: {url: https://x.test, zzz_colour: red}}", "mcp.a.zzz_colour: isn't an option"},
      {"mcp: {a: {url: https://x.test, name: red}}", "mcp.a: unknown options [:name]"},
      {"mcp: {a: {args: []}}", "mcp.a: has a command"},
      {"mcp: {a: {headers: {x: y}}}",
       "mcp.a: has a command to run it, a url to reach it at, or a credential"},
      {"mcp: {a: 1}", "mcp.a: is a server's keys"},
      {"mcp: [a]", "invalid value for :mcp option: expected map"},
      {"harnesses: {c: {args: []}}", "harnesses.c: required :command option not found"},
      {"harnesses: {c: {command: x, timeout: soon}}", "harnesses.c: invalid value for :timeout"},
      {"harnesses: {c: {command: x, zzz_colour: red}}",
       "harnesses.c.zzz_colour: isn't an option"},
      {"sprites: {colour: red}", "sprites: unknown options [:colour]"},
      {"kubernetes: {colour: red}", "kubernetes: unknown options [:colour]"},
      {"sprites: {token: t}\ncomputers: {a: 1}",
       "computers.a: is a computer's keys, with an image"},
      {"sprites: {token: t}\ncomputers: {a: {cpus: 1}}",
       "computers.a: required :image option not found"},
      {"sprites: {token: t}\ncomputers: {a: {image: x, secrets: {T: plain}}}",
       "computers.a.secrets.T: is {credential: NAME} or {key: NAME}"},
      {"events: {secret: s}", "events: required :url option not found"},
      {"events: {url: https://e.test, vault: x}", "events: unknown options [:vault]"},
      {"events: {url: https://e.test, secret: s, types: [wardrik.run.done]}",
       "events: invalid list in :types option"},
      {"media: {bucket: b, colour: red}", "media: unknown options [:colour]"},
      {"media: {token: t}", "media: unknown options [:token]"},
      {"media: {url: https://m.test, keys: k}", "media: unknown options [:keys]"},
      {"media: {url: https://m.test, token: t, bucket: b}", "media: unknown options [:bucket]"},
      {"media: {}", "media: is a bucket's keys, or a service's url"},
      {"harnesses: {c: 1}", "harnesses.c: is a harness's keys, with a command"},
      {"checkouts: {c: 1}", "checkouts.c: is a repository's path"},
      {"rest: {a: {base_url: https://a.test}}", "rest.a: is an API's keys, with one discovery"},
      {"rest: {a: {discovery: d.json, openapi: o.yaml, base_url: x}}",
       "rest.a: is an API's keys, with one discovery"},
      {"rest: {a: {openapi: o.yaml, base_url: x, schemes: {t: basic}}}",
       "rest.a.schemes.t: is bearer, {header: NAME} or {query: NAME}"},
      {"rest: {a: {discovery: d.json}}", "rest.a: required :base_url option not found"},
      {"rest: {a: {discovery: d.json, base_url: x, auth: {oauth2: google}}}",
       "rest.a.auth.oauth2: is {credential: NAME} or {key: NAME}"},
      {"rest: {a: {discovery: d.json, base_url: x, headers: {h: 1}}}",
       "rest.a.headers.h: is {credential: NAME} or {key: NAME}"},
      {"rest: {a: {discovery: d.json, base_url: x, auth: [k]}}",
       "rest.a.auth: is a source for each name"},
      {"rest: {a: {discovery: d.json, base_url: x, egress: any}}",
       "rest.a: unknown options [:egress]"},
      {"orgs: {growth: {rest: [ga4]}}", "orgs.growth.rest: names ga4, which rest doesn't define"},
      {"checkouts: {c: {base: main}}", "checkouts.c: required :path option not found"},
      {"oauth: {providers: {g: {zzz_colour: red}}}",
       "oauth.providers.g: unknown options [:zzz_colour]"},
      {"oauth: {providers: {g: {issuer: x, key: mine}}}",
       "oauth.providers.g: unknown options [:key]"},
      {"oauth: {providers: {g: {issuer: x, name: red}}}",
       "oauth.providers.g: unknown options [:name], valid options are: [:issuer,"},
      {"oauth: {providers: {g: {issuer: x, flow: carrier_pigeon}}}",
       "oauth.providers.g: invalid value for :flow option: expected one of [:browser, :device]"},
      {"oauth: {providers: {g: {scopes: [a]}}}",
       "oauth.providers.g: The g provider needs an :issuer"},
      {"oauth: {providers: {g: 1}}", "oauth.providers.g: is a map of options"},
      {"oauth: {providers: [g]}", "oauth.providers: is a provider for each name"},
      {"oauth: {page: https://x.test}",
       "oauth: unknown options [:page], valid options are: [:client_name, :req_options]"},
      {"oauth: {client_name: 1}", "oauth: invalid value for :client_name option"},
      {"oauth: 1", "invalid value for :oauth option: expected map"},
      {"channels: {Slack: {type: slack}}", "channels.Slack: isn't a channel's name"},
      {"channels: {slack: {type: teams}}", "channels.slack.type: is the kind of channel"},
      {"channels: {slack: {token: t}}", "channels.slack.type: is the kind of channel"},
      {"channels: {slack: {type: slack, owner: acme}}",
       "channels.slack: unknown options [:owner], valid options are: [:token,"},
      {"channels: {slack: {type: slack, identities: x}}",
       "channels.slack: unknown options [:identities]"},
      {"channels: {slack: {type: slack, zzz_colour: red}}",
       "channels.slack: unknown options [:zzz_colour], valid options are: [:token,"},
      {"channels: {slack: {type: slack, approvers: [maria]}}",
       "channels.slack: unknown options [:approvers]"},
      {"channels: {slack: {type: slack, members: {U1: ana}}}",
       "channels.slack: invalid map in :members option"},
      {"channels: {slack: {type: slack, members: {U1: user:ana}}}",
       "is user:admin or a person in an org, such as user:acme/@ana, not \"user:ana\""},
      {"channels: {slack: {type: slack, members: {U1: user:acme}}}",
       "is user:admin or a person in an org, such as user:acme/@ana, not \"user:acme\""},
      {"channels: {slack: {type: slack, domains: {acme: acme}}}",
       "is an email domain, such as acme.com, not \"acme\""},
      {"channels: {slack: {type: slack, domains: {acme.com: acme/@ana}}}",
       "is an org, such as acme, not \"acme/@ana\""},
      {"channels: {slack: {type: slack, unmapped_members: allow}}",
       "channels.slack: unknown options [:unmapped_members]"},
      {"channels: {slack: {type: slack, req_options: {zzz_frob: 1}}}",
       "channels.slack.req_options.zzz_frob: isn't an option"},
      {"channels: [a]", "invalid value for :channels option: expected map"},
      {"vault: {keys: k}", "vault: invalid value for :keys option"},
      {"http: {port: high}", "http: invalid value for :port option: is a port number"},
      {"http: {ip: here}", "http: invalid value for :ip option: is an address"},
      {"http: 1", "invalid value for :http option: expected keyword list"},
      {"defaults: 1", "invalid value for :defaults option: expected map"},
      {"brave: {key: x}", "brave: unknown options [:key], valid options are: [:api_key]"},
      {"services: {web_search: {url: https://s.test}}",
       "services.web_search: required :bearer_token option not found, received options: [:url]"},
      {"services: {web_search: {url: s.test, bearer_token: K}}",
       "services.web_search.url: is an http or https URL"},
      {"services: {web_search: {url: https://s.test, bearer_token: tok_4f9a}}",
       "services.web_search.bearer_token: is the name of a secret, such as SEARCH_TOKEN, and not the token. " <>
         "Seal the token with wardrik vault put SEARCH_TOKEN --for api_key"},
      {"models: {a:b: 1}",
       "models: unknown options [:a:b], valid options are: [:prices, :options, :endpoints, :gateway]"},
      {"models: {endpoints: {local: {model: zai:glm-5.1}}}",
       "models.endpoints.local: required :base_url option not found"},
      {"models: {endpoints: {local: {model: nope, base_url: x}}}",
       "models.endpoints.local: nope isn't a model"},
      {"models: {prices: {a:b: 1}}", "models.prices.a:b: holds input and output"},
      {"models: {prices: {a:b: {zzz_per: day}}}", "models.prices.a:b.zzz_per: isn't an option"},
      {"models: {prices: {a:b: {input: 1}}}",
       "models.prices.a:b: a:b's price gives its input and output."},
      {"models: {prices: {a:b: {priced_as: nope:nope}}}",
       "models.prices.a:b: nope:nope has no price"},
      {"models: {prices: {a:b: {input: 1, output: 1, markup: lots}}}",
       "models.prices.a:b: a:b's markup is a number."},
      {"models: {options: {temprature: 1}}", "models.options: unknown options [:temprature]"},
      {"models: {options: {temperature: hot}}", "models.options: invalid value for :temperature"},
      {"models: {gateway: {fallbacks: {nope:nope: []}}}",
       "models.gateway: invalid value for :fallbacks"},
      {"models: {gateway: {limits: {anthropic: {rpm: 1}}}}",
       "models.gateway.limits.anthropic: unknown options [:rpm]"},
      {"models: {gateway: {breaker: {failures: 0}}}",
       "models.gateway.breaker: invalid value for :failures"},
      {"models: {gateway: {colour: red}}", "models.gateway: unknown options [:colour]"},
      {"models: {gateway: {endpoints: [local]}}", "models.gateway: unknown options [:endpoints]"},
      {"roles: {r: {rules: [{verbs: [read], kinds: [agnt]}]}}",
       "roles.r.rules.0: invalid list in :kinds option"},
      {"roles: {r: {rules: [{verbs: [read]}]}}", "roles.r.rules.0: required :kinds option"},
      {"roles: {r: {rules: [{verbs: [read], kinds: [agent], colour: red}]}}",
       "roles.r.rules.0: unknown options [:colour]"},
      {"roles: {r: {}}", "roles.r: required :rules option not found"},
      {"roles: [r]", "invalid value for :roles option: expected map"},
      {"bindings: [{org: default, role: auditor, subjects: [user:default/@ana]}]",
       "bindings.0.role: names auditor, which roles doesn't declare"},
      {"bindings: [{org: growth, role: operator, subjects: [user:default/@ana]}]",
       "bindings.0.org: names growth, which config.yaml doesn't declare"},
      {"bindings: [{org: default, role: operator, subjects: [team:ana]}]",
       "bindings.0: invalid list in :subjects option: invalid value for list element at position 0: \"team:ana\" isn't user:ORG/@PERSON, group:NAME or agent:NAME"},
      {"bindings: [{org: default, role: operator, subjects: [agent:payments/triage]}]",
       "\"agent:payments/triage\" isn't user:ORG/@PERSON, group:NAME or agent:NAME"},
      {"bindings: [{org: default, role: operator, subjects: [user:ana]}]",
       "\"user:ana\" isn't user:ORG/@PERSON, group:NAME or agent:NAME"},
      {"bindings: [{org: default, role: operator, subjects: [user:default]}]",
       "\"user:default\" isn't user:ORG/@PERSON, group:NAME or agent:NAME"},
      {~s(bindings: [{org: "*", role: operator, subjects: [agent:triage]}]),
       "bindings.0.subjects: names an agent, which is an org's; bind it in its org"},
      {"bindings: [{org: default, role: operator, subjects: [ana]}]",
       "bindings.0: invalid list in :subjects option"},
      {"bindings: [{org: default, role: operator}]", "bindings.0: required :subjects option"},
      {"bindings: {a: 1}", "invalid value for :bindings option: expected list"},
      {"org: ${MISSING}", "names ${MISSING}, which neither"},
      {"- a", "is a set of keys"},
      {"a: [", "isn't YAML"}
    ]

    for {yaml, why} <- refused do
      assert {:error, message} = read(context, yaml)
      assert message =~ why, "#{yaml} said #{message}"
    end
  end

  test "reads ${NAME} from the vault where the environment doesn't set it", context do
    write(context, "config.yaml", "org: ${ORG}\ndefaults: {model: \"${MODEL}\"}\n")
    vault = fn name -> if name == "ORG", do: {:ok, "acme"}, else: :error end
    dirs = Dirs.new(context.env)

    assert {:ok, %Config{org: "acme"}} =
             Config.read(dirs, Map.put(context.env, "MODEL", "m"), vault)

    assert {:error, why} = Config.read(dirs, context.env, vault)

    assert why =~
             "names ${MODEL}, which neither the environment, the env file nor the vault holds"

    write(context, "config.yaml", "http: {port: \"${PORT}\"}\n")
    assert {:error, why} = Config.read(dirs, context.env, fn _name -> {:ok, "1"} end)
    assert why =~ "names ${PORT}, which neither the environment nor the env file sets"
    assert {:error, _why} = Config.bootstrap(dirs, context.env)
  end

  test "reads the agents' workspaces other agents may mount, by exact name", context do
    yaml = """
    workspace:
      shared:
        agent:runbooks: {read: [agent:triage], write: [agent:ops]}
    """

    assert {:ok,
            %Config{workspace: [shared: %{"runbooks" => %{read: ["triage"], write: ["ops"]}}]}} =
             read(context, yaml)

    for shared <- [
          "{\"agent:runbooks\": {read: \"agent:acme\"}}",
          "{\"agent:runbooks\": {read: [\"agent:*\"]}}",
          "{\"agent:runbooks\": {write: [\"agent:acme/triage\"]}}",
          "{\"agent:runbooks\": {write: [triage]}}",
          "{runbooks: {read: [\"agent:triage\"]}}",
          "{\"agent:*\": {read: [\"agent:triage\"]}}",
          "{acme/runbooks: {read: [triage]}}"
        ] do
      assert {:error, why} = read(context, "workspace: {shared: #{shared}}")

      assert why =~
               "the key is agent:NAME, and the value holds read and write, each a list of agent:NAME",
             shared
    end

    assert {:error, why} = read(context, "workspace: {trees: {}}")
    assert why =~ "workspace: holds shared"
  end

  test "reads an empty file as the defaults", context do
    assert {:ok, %Config{org: "default"}} = read(context, "")
  end

  test "reads a config like one in use, with a query string in an endpoint", context do
    yaml = """
    org: mode
    defaults:
      model: zai_coding_plan:glm-5.3
    mcp:
      github:
        url: https://api.githubcopilot.com/mcp/x/repos/readonly
        credential: github
        only: [list_commits, get_commit, search_repositories]
    oauth:
      providers:
        github:
          resource: https://api.githubcopilot.com/mcp/
          issuer: https://github.com/login/oauth
          client_id: ${GITHUB_CLIENT_ID}
          client_secret: ${GITHUB_CLIENT_SECRET}
          scopes: [repo]
          flow: device
        google:
          issuer: https://accounts.google.com
          authorization_endpoint: https://accounts.google.com/o/oauth2/v2/auth?access_type=offline&prompt=consent
          token_endpoint: https://oauth2.googleapis.com/token
          client_id: ${GOOGLE_CLIENT_ID}
          client_secret: ${GOOGLE_CLIENT_SECRET}
          scopes:
            - https://www.googleapis.com/auth/adwords
            - https://www.googleapis.com/auth/youtube.upload
          flow: browser
    channels:
      slack:
        type: slack
        token: ${SLACK_BOT_TOKEN}
        app_token: ${SLACK_APP_TOKEN}
        members: {U1: user:acme/@jon}
    vault:
      keys: ["${WARDRIK_VAULT_KEY}"]
    brave:
      api_key: ${BRAVE_API_KEY}
    http:
      port: 4747
      ip: 127.0.0.1
    """

    env =
      Map.new(
        ~w(GITHUB_CLIENT_ID GITHUB_CLIENT_SECRET GOOGLE_CLIENT_ID GOOGLE_CLIENT_SECRET SLACK_BOT_TOKEN
           SLACK_APP_TOKEN WARDRIK_VAULT_KEY BRAVE_API_KEY),
        &{&1, "fake-#{String.downcase(&1)}"}
      )

    assert {:ok, config} = read(context, yaml, env)

    dirs = Dirs.new(context.env)
    assert {:ok, %{keys: ["fake-wardrik_vault_key"]}} = Config.bootstrap(dirs, env)

    providers = Map.new(config.oauth[:providers])

    assert providers["google"][:authorization_endpoint] ==
             "https://accounts.google.com/o/oauth2/v2/auth?access_type=offline&prompt=consent"

    assert providers["google"][:flow] == :browser
    assert providers["google"][:client_id] == "fake-google_client_id"
    assert providers["github"][:flow] == :device
    assert config.oauth[:page] == "http://127.0.0.1:4747/oauth"
    assert config.brave == "fake-brave_api_key"
    assert config.deployment_keys == true

    assert {:ok, _opts} =
             NimbleOptions.validate(
               [
                 name: MyApp.Wardrik,
                 mcp: config.mcp,
                 channels: config.channels,
                 authorizer: {WardrikDaemon.Authorizer, config.access},
                 resolver: {WardrikDaemon.Resolver, %{}}
               ] ++
                 config.wardrik ++
                 [
                   oauth:
                     Keyword.delete(config.oauth, :providers) ++
                       [resolver: {WardrikDaemon.OAuthApps, %{}}]
                 ],
               Wardrik.schema()
             )
  end

  test "takes the libraries' options each section passes on", context do
    yaml = """
    deployment: acme-prod
    deployment_keys: false
    idle_timeout: infinity
    approval_timeout: 3600
    timezone: America/Los_Angeles
    retention: 90
    triggers: {reconcile: 60000, req_options: {receive_timeout: 5000}}
    agents: {max: 1000, max_per_node: 500, max_memory: 80, max_cpu: 90, hibernate_after: 60}
    mcp:
      docs: {url: https://docs.test/mcp, cost: {usd: 0.01}, max_result_bytes: 4096}
    oauth:
      client_name: Acme agents
      req_options: {receive_timeout: 5000}
      providers:
        google:
          issuer: https://accounts.google.com
          client_auth: basic
          authorization_params: {access_type: offline, prompt: consent}
    channels:
      slack:
        type: slack
        signing_secret: s
        offering: Ask for @triage here.
        deciding: Ask @maria.
        joining: Link your account first.
        member_groups: [team]
        req_options: {receive_timeout: 5000}
    """

    assert {:ok, config} = read(context, yaml)

    refute config.deployment_keys

    assert config.wardrik == [
             agents: [
               hibernate_after: 60,
               max: 1000,
               max_cpu: 90,
               max_memory: 80,
               max_per_node: 500
             ],
             approval_timeout: 3600,
             deployment: "acme-prod",
             idle_timeout: :infinity,
             retention: 90,
             timezone: "America/Los_Angeles",
             triggers: [reconcile: 60_000, req_options: [receive_timeout: 5000]]
           ]

    assert [{"docs", docs}] = config.mcp
    assert docs[:cost] == [usd: 0.01]
    assert docs[:max_result_bytes] == 4096

    assert [client_name: "Acme agents", req_options: [receive_timeout: 5000]] =
             Keyword.drop(config.oauth, [:page, :providers])

    assert [{"google", google}] = config.oauth[:providers]
    assert google[:client_auth] == :basic
    assert google[:authorization_params] == %{"access_type" => "offline", "prompt" => "consent"}

    assert [{"slack", {WardrikSlack, slack}}] = config.channels
    assert slack[:installations] == :stored
    assert slack[:offering] == "Ask for @triage here."
    assert slack[:deciding] == "Ask @maria."
    assert {WardrikDaemon.ChannelMembers, identities} = slack[:identities]
    assert identities[:joining] == "Link your account first."
    assert identities[:member_groups] == ["team"]
    assert slack[:req_options] == [receive_timeout: 5000]
  end

  test "reads a Discord channel, with members by their quoted user IDs", context do
    yaml = """
    channels:
      discord:
        type: discord
        token: t
        message_content: false
        members: {"123456789012345678": user:acme/@jon}
        direct: assistant
    """

    assert {:ok, config} = read(context, yaml)
    assert [{"discord", {WardrikDiscord, discord}}] = config.channels
    assert discord[:token] == "t"
    assert discord[:message_content] == false
    refute Keyword.has_key?(discord, :installations)
    assert {WardrikDaemon.ChannelMembers, members} = discord[:identities]
    assert members[:members] == %{"123456789012345678" => "acme/@jon"}

    assert {:error, message} = read(context, "channels: {discord: {type: discord, app_token: x}}")
    assert message =~ "channels.discord: unknown options [:app_token]"
  end

  test "reads a Telegram channel, with members by their quoted user IDs", context do
    yaml = """
    channels:
      telegram:
        type: telegram
        token: t
        members: {"123456789": user:acme/@jon}
        direct: assistant
    """

    assert {:ok, config} = read(context, yaml)
    assert [{"telegram", {WardrikTelegram, telegram}}] = config.channels
    assert telegram[:agents] == {WardrikDaemon.Direct, name: "assistant"}
    assert {WardrikDaemon.ChannelMembers, members} = telegram[:identities]
    assert members[:members] == %{"123456789" => "acme/@jon"}

    assert {:error, message} = read(context, "channels: {chat: {type: pager, token: t}}")
    assert message =~ "channels.chat.type: is the kind of channel: slack, discord or telegram"
  end

  test "reads a credential broker, with its secret from the environment", context do
    yaml = """
    broker:
      url: https://broker.internal/credentials
      secret: "${BROKER_SECRET}"
      credentials: [gmail, github]
    """

    write(context, "config.yaml", yaml)
    env = Map.put(context.env, "BROKER_SECRET", "whsec_s3cret")

    dirs = Dirs.new(context.env)
    assert {:ok, config} = Config.read(dirs, env)

    assert Enum.sort(config.wardrik[:broker]) == [
             credentials: ["gmail", "github"],
             req_options: [],
             secret: "whsec_s3cret",
             url: "https://broker.internal/credentials"
           ]

    assert {:error, why} = read(context, "broker: {url: https://broker.internal}\n")
    assert why =~ "broker"
  end

  test "starts no OAuth without oauth, and checks keys before the vault opens", context do
    assert {:ok, %Config{oauth: nil}} = read(context, "org: acme\n")

    assert {:ok, %Config{oauth: oauth}} = read(context, "oauth: {}\n")

    assert Keyword.take(oauth, [:client_name, :providers]) == [
             client_name: "Wardrik",
             providers: []
           ]

    assert {:ok, %Config{oauth: oauth}} = read(context, "name: Acme agents\noauth: {}\n")
    assert oauth[:client_name] == "Acme agents"

    assert {:ok, %Config{oauth: oauth}} =
             read(context, "name: Acme agents\noauth: {client_name: Acme apps}\n")

    assert oauth[:client_name] == "Acme apps"

    write(context, "config.yaml", "nope: 1\n")
    dirs = Dirs.new(context.env)
    assert {:error, why} = Config.bootstrap(dirs, context.env)
    assert why =~ "unknown options [:nope]"
  end
end
