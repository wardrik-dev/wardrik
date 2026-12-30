defmodule WardrikDaemon.MixProject do
  use Mix.Project

  def project do
    [
      app: :wardrik_daemon,
      version: "0.1.55",
      elixir: "~> 1.20",
      description:
        "The open-source server for running agents. Install it once, and connect from any app.",
      package: package(),
      docs: [
        main: "readme",
        skip_undefined_reference_warnings_on: ["CHANGELOG.md"],
        extras: ["README.md", "CHANGELOG.md"]
      ],
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      aliases: aliases(),
      releases: releases(),
      dialyzer: [
        plt_add_apps: [:mix, :ex_unit, :opentelemetry, :opentelemetry_experimental],
        plt_core_path: "priv/plts",
        plt_local_path: "priv/plts",
        # Sibling packages are path deps, which mix.lock leaves out. They're analysed with this one
        # instead of kept in the PLT, so the PLT is current whenever mix.lock is.
        plt_ignore_apps: siblings(),
        paths: Enum.map([:wardrik_daemon | siblings()], &"_build/#{Mix.env()}/lib/#{&1}/ebin")
      ],
      deps: deps()
    ]
  end

  def cli, do: [preferred_envs: [precommit: :test]]

  def application do
    [
      mod: {WardrikDaemon.Application, []},
      extra_applications: [:logger, :crypto]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  defp package do
    [
      licenses: ["Apache-2.0"],
      links: %{
        "GitHub" => "https://github.com/wardrik-dev/wardrik/tree/main/packages/wardrik_daemon"
      },
      files:
        ~w(lib priv/front_door.md priv/openapi.json rel mix.exs README.md CHANGELOG.md LICENSE)
    ]
  end

  defp releases do
    [
      wardrikd: [
        include_executables_for: [:unix],
        applications: [
          opentelemetry_exporter: :load,
          opentelemetry: :load,
          opentelemetry_experimental: :load
        ],
        steps: [:assemble, :tar]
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

  defp deps do
    [
      sibling(:wardrik, "~> 0.1.37"),
      sibling(:wardrik_slack, "~> 0.1.5"),
      sibling(:wardrik_discord, "~> 0.1.4"),
      sibling(:wardrik_telegram, "~> 0.1.0"),
      sibling(:wardrik_lua, "~> 0.1.1"),
      sibling(:wardrik_brave, "~> 0.1.3"),
      sibling(:wardrik_gateway, "~> 0.1.4"),
      sibling(:wardrik_research, "~> 0.1.1"),
      sibling(:wardrik_acp, "~> 0.1.2"),
      sibling(:wardrik_rest, "~> 0.1.3"),
      sibling(:wardrik_computer, "~> 0.1.7"),
      sibling(:wardrik_web, "~> 0.1.36"),
      {:phoenix, "~> 1.8"},
      {:phoenix_live_view, "~> 1.2"},
      {:req, "~> 0.5"},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:ecto_sql, "~> 3.13"},
      {:postgrex, "~> 0.22"},
      {:yaml_elixir, "~> 2.12"},
      {:ymlr, "~> 5.1"},
      {:libcluster, "~> 3.6"},
      {:owl, "~> 0.13"},
      {:telemetry, "~> 1.0"},
      {:opentelemetry, "~> 1.7", runtime: false},
      {:opentelemetry_api, "~> 1.5"},
      {:opentelemetry_exporter, "~> 1.11", runtime: false},
      {:opentelemetry_experimental, "~> 0.6.0", runtime: false},
      {:opentelemetry_bandit, "~> 0.3.0"},
      {:opentelemetry_phoenix, "~> 2.0"},
      {:opentelemetry_ecto, "~> 1.2"},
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
