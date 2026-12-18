defmodule BeamExport.MixProject do
  use Mix.Project

  @version "0.3.0"
  @source_url "https://github.com/HataluliRandima/beam_export"

  def project do
    [
      app: :beam_export,
      version: @version,
      elixir: "~> 1.17",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      package: package(),
      description: description(),
      docs: docs(),
      deps: deps(),
      dialyzer: [
        # Optional dependencies must be in the PLT, or every call into them is
        # reported as an unknown function.
        plt_add_apps: [:mix, :ecto, :ecto_sql, :plug, :decimal, :exceed],
        plt_local_path: "priv/plts",
        plt_core_path: "priv/plts",
        flags: [:error_handling, :extra_return, :missing_return, :underspecs]
      ],
      test_coverage: [
        # Test support code (repos, schemas, parsers) is not library code.
        ignore_modules: [~r/^BeamExport\.Test\./, BeamExport.DataCase],
        summary: [threshold: 90]
      ]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  def application do
    [
      # :crypto generates unpredictable temporary file names.
      extra_applications: [:crypto]
    ]
  end

  defp deps do
    [
      {:telemetry, "~> 1.0"},
      # Decimal 3 is required by current Ecto releases; 2.x by older ones.
      {:decimal, "~> 2.0 or ~> 3.0", optional: true},
      {:ecto, "~> 3.10", optional: true},
      # Only referenced (behind a compile-time guard) to support the Ecto SQL
      # sandbox in users' test suites; declared so that it compiles first.
      {:ecto_sql, "~> 3.10", optional: true},
      {:plug, "~> 1.14", optional: true},
      # XLSX exports (format: :xlsx).
      {:exceed, "~> 0.7", optional: true},

      # Test and Dev dependencies
      {:nimble_csv, "~> 1.2", only: :test},
      # Read NDJSON and XLSX output back in tests.
      {:jason, "~> 1.4", only: [:dev, :test]},
      {:xlsx_reader, "~> 0.8", only: :test},
      {:ecto_sqlite3, "~> 0.15", only: [:dev, :test]},
      {:postgrex, "~> 0.19", only: :test},
      {:myxql, "~> 0.7", only: :test},
      {:benchee, "~> 1.0", only: [:dev, :test]},
      {:stream_data, "~> 1.0", only: [:dev, :test]},
      {:mix_audit, "~> 2.1", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:ex_doc, "~> 0.31", only: :dev, runtime: false}
    ]
  end

  defp description do
    "Memory-bounded CSV, Excel (XLSX) and NDJSON exports from Ecto queries and " <>
      "enumerables to files, iodata and Plug/Phoenix downloads, without holding " <>
      "database connections for slow clients."
  end

  defp package do
    [
      maintainers: ["HataluliRandima"],
      licenses: ["Apache-2.0"],
      links: %{
        "GitHub" => @source_url,
        "Changelog" => "#{@source_url}/blob/master/CHANGELOG.md"
      },
      files: ~w(lib .formatter.exs mix.exs README.md LICENSE CHANGELOG.md)
    ]
  end

  defp docs do
    [
      main: "readme",
      source_ref: "v#{@version}",
      source_url: @source_url,
      extras: [
        "README.md",
        "guides/phoenix-downloads.md",
        "guides/background-exports-oban.md",
        "guides/staged-vs-chunked.md",
        "CHANGELOG.md",
        "ROADMAP.md",
        "LICENSE"
      ],
      groups_for_extras: [
        Guides: ~r{guides/}
      ],
      groups_for_modules: [
        Integrations: [BeamExport.Plug, BeamExport.Telemetry],
        Errors: [
          BeamExport.EncodeError,
          BeamExport.ExportError,
          BeamExport.LimitError,
          BeamExport.MappingError,
          BeamExport.PreloadError,
          BeamExport.TimeoutError
        ]
      ]
    ]
  end
end
