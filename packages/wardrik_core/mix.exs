defmodule WardrikCore.MixProject do
  use Mix.Project

  def project do
    [
      app: :wardrik_core,
      version: "0.1.18",
      elixir: "~> 1.20",
      description:
        "The agent processes that Wardrik is built on. Agents survive a crash, wait for a person, " <>
          "and run every call through your code.",
      package: package(),
      docs: docs(),
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      aliases: aliases(),
      dialyzer: [
        plt_add_apps: [:mix, :ex_unit, :ekv],
        plt_core_path: "priv/plts",
        plt_local_path: "priv/plts"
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

  defp package do
    [
      licenses: ["Apache-2.0"],
      links: %{
        "GitHub" => "https://github.com/wardrik-dev/wardrik/tree/main/packages/wardrik_core"
      },
      files: ~w(lib mix.exs README.md CHANGELOG.md LICENSE)
    ]
  end

  defp docs do
    [
      main: "readme",
      skip_undefined_reference_warnings_on: ["CHANGELOG.md"],
      extras: [
        "README.md",
        "pages/running-agents.md",
        "pages/tools.md",
        "pages/middleware.md",
        "pages/principals.md",
        "pages/credentials.md",
        "pages/tracing.md",
        "pages/events.md",
        "CHANGELOG.md"
      ],
      groups_for_extras: [Guides: ~r"pages/"],
      groups_for_modules: [
        "Start here": [
          WardrikCore
        ],
        Tools: [
          Wardrik.Capability,
          Wardrik.Tool,
          Wardrik.ToolCall,
          Wardrik.Tool.Confirmation,
          Wardrik.Tool.Challenge,
          Wardrik.Tool.UnavailableError,
          Wardrik.Tool.Group,
          Wardrik.ToolGroups,
          Wardrik.Search,
          Wardrik.Search.Request
        ],
        "Users and credentials": [
          Wardrik.Principal,
          Wardrik.Credentials,
          Wardrik.Credentials.Request,
          Wardrik.Credentials.Authorization,
          Wardrik.Credentials.Endpoint,
          Wardrik.Keys,
          Wardrik.Keys.Request
        ],
        Middleware: [
          Wardrik.Middleware,
          Wardrik.Context,
          Wardrik.Resume,
          WardrikCore.Retry,
          WardrikCore.Retry.Exhausted
        ],
        "Events and tracing": [
          WardrikCore.Event,
          WardrikCore.Events,
          WardrikCore.Telemetry,
          WardrikCore.Span,
          Wardrik.Reason
        ],
        "Workflow runners": [
          Wardrik.Runner,
          Wardrik.Runner.Step,
          Wardrik.Runner.Result,
          Wardrik.Runner.Script
        ],
        "Storage and restarts": [
          WardrikCore.Backends.MemoryStore,
          WardrikCore.Configure,
          WardrikCore.Sleep,
          Wardrik.Format
        ],
        "How WardrikCore works inside": [
          ~r/^/
        ]
      ]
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
      {:req_llm, "~> 1.28"},
      {:jsv, "~> 0.28"},
      {:durable_server, "0.1.9"},
      {:telemetry, "~> 1.0"},
      {:ekv, "~> 0.4.8", optional: true},
      {:mimic, "~> 2.4", only: :test},
      {:ex_doc, "~> 0.34", only: :dev, runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:ex_slop, "~> 0.4", only: [:dev, :test], runtime: false},
      {:ex_dna, "~> 1.5", only: [:dev, :test], runtime: false},
      {:ex_crap, "~> 0.1.0", only: [:dev, :test], runtime: false},
      {:reach, "~> 2.8", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false}
    ]
  end
end
