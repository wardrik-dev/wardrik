defmodule Wardrik.MixProject do
  use Mix.Project

  def project do
    [
      app: :wardrik,
      version: "0.1.41",
      elixir: "~> 1.20",
      description:
        "Runs agents in your Elixir app, with policies, approvals, budgets and crash recovery. " <>
          "The library that the Wardrik server is built on.",
      package: package(),
      docs: docs(),
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      test_coverage: [ignore_modules: ignored_by_coverage()],
      aliases: aliases(),
      dialyzer: [
        plt_add_apps: [:mix, :ex_unit, :ecto, :ecto_sql, :postgrex, :db_connection, :xmerl],
        plt_core_path: "priv/plts",
        plt_local_path: "priv/plts",
        # Sibling packages are path deps, which mix.lock leaves out. They're analysed with this one
        # instead of kept in the PLT, so the PLT is current whenever mix.lock is.
        plt_ignore_apps: siblings(),
        paths: Enum.map([:wardrik | siblings()], &"_build/#{Mix.env()}/lib/#{&1}/ebin")
      ],
      deps: deps()
    ]
  end

  def cli, do: [preferred_envs: [precommit: :test]]

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      extra_applications: [:logger]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  defp ignored_by_coverage do
    support = [
      Wardrik.Store.Conformance,
      Wardrik.Store.DurableConformance,
      Wardrik.Store.Counter,
      Wardrik.Store.TestRepo,
      Wardrik.Store.TestMigration,
      Wardrik.Store.TestIndexMigration,
      Wardrik.Store.TestScopedIndexMigration,
      Wardrik.Test.AwakeStore,
      Wardrik.Store.Test.S3Bucket,
      Wardrik.Store.Ecto.Repo.V1,
      Wardrik.OAuth.GitHub,
      Wardrik.OAuth.TestHook
    ]

    if System.get_env("DATABASE_URL"),
      do: support,
      else:
        support ++
          [
            Wardrik.Store.Ecto,
            Wardrik.Store.Ecto.AwakeIndex,
            Wardrik.Store.Ecto.Migration,
            Wardrik.Store.Ecto.Repo,
            Wardrik.Store.Ecto.Repo.V1
          ]
  end

  defp docs do
    [
      main: "readme",
      skip_undefined_reference_warnings_on: ["CHANGELOG.md"],
      extras: [
        "README.md",
        "pages/getting-started.md",
        "pages/first-tool.md",
        "pages/first-approval.md",
        "pages/add-to-your-app.md",
        "pages/users-and-agents.md",
        "pages/talking.md",
        "pages/definitions.md",
        "pages/files.md",
        "pages/triggers.md",
        "pages/workflows.md",
        "pages/policies.md",
        "pages/approvals.md",
        "pages/access.md",
        "pages/events.md",
        "pages/servers.md",
        "pages/credentials.md",
        "pages/chat.md",
        "pages/http.md",
        "pages/operations.md",
        "pages/running-wardrik.md",
        "pages/several-runtimes.md",
        "pages/storage.md",
        "pages/tuning.md",
        "pages/testing.md",
        "notebooks/tour-demo.livemd",
        "notebooks/policies-demo.livemd",
        "notebooks/approvals-demo.livemd",
        "notebooks/tools-demo.livemd",
        "notebooks/budgets-demo.livemd",
        "notebooks/durability-demo.livemd",
        "notebooks/triggers-demo.livemd",
        "notebooks/events-demo.livemd",
        "notebooks/access-demo.livemd",
        "CHANGELOG.md"
      ],
      groups_for_modules: [
        "Start here": [
          Wardrik,
          Wardrik.Authorizer.AllowAll,
          Wardrik.Resolver.Nobody
        ],
        "Your users": [
          Wardrik.Authorizer,
          Wardrik.Authorizer.Request,
          Wardrik.Resolver,
          Wardrik.Resolver.Request,
          Wardrik.Resolved
        ],
        "Rules and budgets": [
          Wardrik.Policy,
          Wardrik.Policy.Budget,
          Wardrik.Policy.Judge,
          Wardrik.Policy.Decision,
          Wardrik.Policy.Replay,
          Wardrik.Policy.Replay.Change,
          Wardrik.Policy.Record,
          Wardrik.DecisionLog,
          Wardrik.Ceiling,
          Wardrik.Ceiling.Approval,
          Wardrik.Ceiling.Ask,
          Wardrik.Ceiling.Spent
        ],
        "What agents can use": [
          Wardrik.AgentTools,
          Wardrik.OperationTools,
          Wardrik.SurfaceTools,
          Wardrik.Suggestions.Tool,
          Wardrik.HostOperations,
          Wardrik.ToolSets,
          Wardrik.Workspace,
          Wardrik.Workspace.Agents,
          Wardrik.Workspace.Knowledge,
          Wardrik.Compaction,
          Wardrik.Digest
        ],
        Triggers: [
          Wardrik.Triggers,
          Wardrik.Triggers.Trigger,
          Wardrik.Triggers.Runs,
          Wardrik.Triggers.Webhook,
          Wardrik.Triggers.Webhook.Hmac,
          Wardrik.Triggers.Feed,
          Wardrik.Triggers.Source,
          Wardrik.Triggers.Source.Poll,
          Wardrik.Triggers.Handoff
        ],
        Workflows: [
          Wardrik.Workflow,
          Wardrik.Workflow.Job,
          Wardrik.Workflow.Step,
          Wardrik.Workflow.Ask,
          Wardrik.Workflow.Call,
          Wardrik.Workflow.Shell,
          Wardrik.Workflow.Input,
          Wardrik.Workflow.Result,
          Wardrik.Workflow.SendBack,
          Wardrik.Workflow.Strategy,
          Wardrik.Workflow.Concurrency,
          Wardrik.Workflow.Triggers,
          Wardrik.Expression,
          Wardrik.Expression.Template,
          Wardrik.Runner.Local,
          Wardrik.AgentDirectory,
          Wardrik.AgentDirectory.Request
        ],
        "Events and notices": [
          Wardrik.Listener,
          Wardrik.Sink,
          Wardrik.Views.Runs,
          Wardrik.Views.Timeline,
          Wardrik.Notify,
          Wardrik.Notify.Agent,
          Wardrik.Notify.Room,
          Wardrik.Notify.Webhook,
          Wardrik.Notify.Route
        ],
        "Tools from other services": [
          Wardrik.MCP,
          Wardrik.MCP.Server,
          Wardrik.MCP.UnavailableError,
          Wardrik.Egress,
          Wardrik.Workers,
          Wardrik.Workers.LostError
        ],
        "Credentials and sign-in": [
          Wardrik.Vault,
          Wardrik.Vault.Secret,
          Wardrik.Credentials.Broker,
          Wardrik.Credentials.Broker.Server,
          Wardrik.OAuth,
          Wardrik.OAuth.Provider,
          Wardrik.OAuth.Plug,
          Wardrik.OAuth.Resolver,
          Wardrik.OAuth.Resolver.Request
        ],
        "Chat apps": [
          Wardrik.Chat,
          Wardrik.Chat.Identities,
          Wardrik.Chat.Identities.Request,
          Wardrik.Chat.Agents,
          Wardrik.Chat.Agents.Request,
          Wardrik.Chat.Prompts,
          Wardrik.Chat.Prompts.Fixed,
          Wardrik.Chat.Prompts.Request,
          Wardrik.Channels,
          Wardrik.Chat.Installations.Token,
          Wardrik.Chat.Installations.Stored
        ],
        HTTP: [
          Wardrik.HTTP,
          Wardrik.HTTP.Endpoint,
          Wardrik.HTTP.Authenticator,
          Wardrik.HTTP.Authenticator.Request,
          Wardrik.HTTP.Authenticator.Name,
          Wardrik.HTTP.MCP,
          Wardrik.HTTP.BodyReader,
          Wardrik.HTTPHosts
        ],
        Storage: [
          Wardrik.Store,
          Wardrik.Store.EKV,
          Wardrik.Store.Ecto,
          Wardrik.Store.Ecto.Migration,
          Wardrik.Store.S3,
          Wardrik.Store.S3.Error,
          Wardrik.Store.ETS,
          Wardrik.Store.Dump,
          Wardrik.Store.UnreadableError
        ],
        Testing: [
          Wardrik.Testing.Model,
          Wardrik.Testing.Server,
          Wardrik.Testing.Script
        ],
        "Extend Wardrik": [
          Wardrik.Declarations,
          Wardrik.Workflow.Action,
          Wardrik.Workflow.Attempt,
          Wardrik.Store.Adapter,
          Wardrik.Vault.Grants,
          Wardrik.Vault.Grants.Request,
          Wardrik.EventLog,
          Wardrik.EventLog.View,
          Wardrik.EventLog.Timeline,
          Wardrik.EventLog.Runs,
          Wardrik.EventLog.Activity,
          Wardrik.EventLog.Cursor,
          Wardrik.EventLog.CloudEvent
        ],
        "Write a chat adapter": [
          Wardrik.Chat.Answer,
          Wardrik.Chat.Binding,
          Wardrik.Chat.Channel,
          Wardrik.Chat.Inbound,
          Wardrik.Chat.Install,
          Wardrik.Chat.Member,
          Wardrik.Chat.Offer,
          Wardrik.Chat.Outbound,
          Wardrik.Chat.Rating,
          Wardrik.Chat.Rooms,
          Wardrik.Chat.Step,
          Wardrik.Chat.Thread,
          Wardrik.Chat.Waiting,
          Wardrik.Chat.Workspace
        ],
        "Use parts without the runtime": [
          Wardrik.Policy.Middleware,
          Wardrik.Policy.Ask,
          Wardrik.Triggers.Target,
          Wardrik.Triggers.Target.Ask,
          Wardrik.Triggers.Target.Fired,
          Wardrik.Triggers.Target.Secret,
          Wardrik.Store.Durable,
          Wardrik.Today,
          Wardrik.Workspace.Tools,
          Wardrik.Workspace.Spec,
          Wardrik.Workspace.Mount,
          Wardrik.Workspace.Context,
          Wardrik.Workspace.Files,
          Wardrik.Workspace.File
        ],
        "How Wardrik works inside": [
          ~r/^/
        ]
      ],
      groups_for_extras: [
        "Start here":
          ~w(pages/getting-started.md pages/first-tool.md pages/first-approval.md pages/add-to-your-app.md pages/users-and-agents.md),
        "Build agents":
          ~w(pages/talking.md pages/definitions.md pages/files.md pages/triggers.md pages/workflows.md),
        "Control agents":
          ~w(pages/policies.md pages/approvals.md pages/access.md pages/events.md),
        "Connect services":
          ~w(pages/servers.md pages/credentials.md pages/chat.md pages/http.md pages/operations.md),
        "Run in production":
          ~w(pages/running-wardrik.md pages/several-runtimes.md pages/storage.md pages/tuning.md pages/testing.md),
        Livebooks: ~r"notebooks/",
        Changes: ["CHANGELOG.md"]
      ]
    ]
  end

  defp package do
    [
      licenses: ["Apache-2.0"],
      links: %{"GitHub" => "https://github.com/wardrik-dev/wardrik"},
      files: ~w(lib pages notebooks mix.exs README.md CHANGELOG.md LICENSE)
    ]
  end

  defp aliases do
    [
      precommit: [
        "deps.unlock --check-unused",
        "format --check-formatted",
        "credo --strict",
        "ex_dna --max-clones 0",
        "reach.check --arch --smells --strict",
        "test --warnings-as-errors --cover --export-coverage default",
        # In a VM of its own: in the tests' VM, stopping their cover first takes half a minute in CI.
        "cmd env MIX_ENV=test mix test.coverage",
        "crap",
        "dialyzer"
      ]
    ]
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      sibling(:wardrik_core, "~> 0.1.21"),
      sibling(:wardrik_protocol, "~> 0.1.31"),
      sibling(:wardrik_a2ui, "~> 0.1.4"),
      {:durable_server, "~> 0.1.9"},
      {:req, "~> 0.7"},
      {:ekv, "~> 0.4.8"},
      {:jsv, "~> 0.26"},
      {:nimble_options, "~> 1.1"},
      {:group, "~> 0.3.2"},
      {:telemetry, "~> 1.0"},
      {:tz, "~> 0.28"},
      {:crontab, "~> 1.1"},
      {:saxy, "~> 1.6"},
      # 2.2 speaks MCP 2026-07-28 without sending Mcp-Param-* headers (anubis-mcp#332).
      {:anubis_mcp, "~> 2.1.0"},
      {:plug, "~> 1.16"},
      {:bandit, "~> 1.14 and >= 1.14.1"},
      {:websock_adapter, "~> 0.5"},
      {:ecto_sql, "~> 3.13", optional: true},
      {:postgrex, "~> 0.22", optional: true},
      {:mimic, "~> 2.5", only: :test},
      {:ex_doc, "~> 0.34", only: :dev, runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:ex_slop, "~> 0.4", only: [:dev, :test], runtime: false},
      {:ex_dna, "~> 1.5", only: [:dev, :test], runtime: false},
      {:ex_crap, "~> 0.1.0", only: [:dev, :test], runtime: false},
      {:reach, "~> 2.8", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false}
    ]
  end

  # The sibling packages it depends on, directly or through each other. Each mix.exs names its own.
  defp siblings, do: if(System.get_env("WARDRIK_HEX"), do: [], else: reached(__DIR__, []))

  defp reached(dir, seen) do
    ~r/sibling\(:(\w+)/
    |> Regex.scan(File.read!(Path.join(dir, "mix.exs")), capture: :all_but_first)
    |> Enum.map(fn [name] -> String.to_atom(name) end)
    |> Enum.reduce(seen, fn name, seen ->
      if name in seen, do: seen, else: reached(sibling_path(name), [name | seen])
    end)
  end

  # Wardrik's own packages come from this repository, or from Hex with WARDRIK_HEX=1. Publishing
  # sets WARDRIK_HEX=1.
  defp sibling(name, requirement, opts \\ []) do
    if System.get_env("WARDRIK_HEX"),
      do: {name, requirement, opts},
      else: {name, Keyword.put(opts, :path, sibling_path(name))}
  end

  defp sibling_path(name), do: __DIR__ |> Path.join("../../*/#{name}") |> Path.wildcard() |> hd()
end
