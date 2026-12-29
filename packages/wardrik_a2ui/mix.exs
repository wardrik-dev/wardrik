defmodule WardrikA2UI.MixProject do
  use Mix.Project

  def project do
    [
      app: :wardrik_a2ui,
      version: "0.1.4",
      elixir: "~> 1.20",
      description:
        "A2UI 1.0 for Elixir: checks messages against the spec, applies them to surfaces, and " <>
          "resolves their bindings and functions, for any renderer.",
      package: package(),
      docs: [
        main: "readme",
        skip_undefined_reference_warnings_on: ["CHANGELOG.md"],
        extras: ["README.md", "CHANGELOG.md"],
        groups_for_modules: [
          "Start here": [
            WardrikA2UI,
            WardrikA2UI.Surfaces,
            WardrikA2UI.Surface,
            WardrikA2UI.Catalog,
            WardrikA2UI.Error
          ],
          "Draw components": [
            WardrikA2UI.Expression,
            WardrikA2UI.Scope,
            WardrikA2UI.Action,
            WardrikA2UI.Table,
            WardrikA2UI.Series,
            WardrikA2UI.KeyValue
          ],
          "How WardrikA2UI works inside": [~r/^/]
        ]
      ],
      start_permanent: Mix.env() == :prod,
      test_coverage: [ignore_modules: [WardrikA2UI.Schemas]],
      aliases: aliases(),
      dialyzer: [
        plt_add_apps: [:mix, :ex_unit],
        plt_core_path: "priv/plts",
        plt_local_path: "priv/plts"
      ],
      deps: deps()
    ]
  end

  def cli, do: [preferred_envs: [precommit: :test]]

  def application do
    [
      extra_applications: [:logger]
    ]
  end

  defp package do
    [
      licenses: ["Apache-2.0"],
      links: %{
        "GitHub" => "https://github.com/wardrik-dev/wardrik/tree/main/packages/wardrik_a2ui",
        "A2UI" => "https://a2ui.org"
      },
      files: ~w(lib priv/v1_0 priv/wardrik mix.exs README.md CHANGELOG.md LICENSE)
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
        "cmd env MIX_ENV=test mix test.coverage",
        "crap",
        "dialyzer"
      ]
    ]
  end

  defp deps do
    [
      {:jsv, "~> 0.28"},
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
