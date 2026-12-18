defmodule BeamExport.Test.DB do
  @moduledoc false
  # Selects the database the test suite runs against:
  #
  #   mix test                                   # SQLite (default)
  #   BEAM_EXPORT_TEST_DB=postgres mix test      # PostgreSQL
  #   BEAM_EXPORT_TEST_DB=mysql mix test         # MySQL / MariaDB
  #
  # Server connection settings come from DATABASE_URL (defaults:
  # postgres://postgres:postgres@localhost:5432 and
  # mysql://root:mysql@localhost:3306). The adapter is a compile-time
  # choice, so this module asks Mix to recompile it (and the repos that depend on
  # it) whenever the environment variable changes.

  @db System.get_env("BEAM_EXPORT_TEST_DB", "sqlite")

  unless @db in ["sqlite", "postgres", "mysql"] do
    raise "BEAM_EXPORT_TEST_DB must be sqlite, postgres or mysql, got: #{inspect(@db)}"
  end

  def __mix_recompile__?, do: System.get_env("BEAM_EXPORT_TEST_DB", "sqlite") != @db

  @doc "The database name: \"sqlite\", \"postgres\" or \"mysql\"."
  def name, do: @db

  def postgres?, do: @db == "postgres"
  def mysql?, do: @db == "mysql"
  def sqlite?, do: @db == "sqlite"

  @doc "The Ecto adapter for the selected database."
  def adapter do
    case @db do
      "sqlite" -> Ecto.Adapters.SQLite3
      "postgres" -> Ecto.Adapters.Postgres
      "mysql" -> Ecto.Adapters.MyXQL
    end
  end

  @doc """
  Repo configuration for a fresh, uniquely named database. `prefix` names it.
  """
  def config(prefix, extra \\ []) do
    id = System.unique_integer([:positive])

    base =
      case @db do
        "sqlite" ->
          [database: Path.join(System.tmp_dir!(), "#{prefix}_#{id}.db"), journal_mode: :wal]

        server ->
          default =
            if server == "postgres",
              do: "postgres://postgres:postgres@localhost:5432",
              else: "mysql://root:mysql@localhost:3306"

          url = System.get_env("DATABASE_URL", default)

          (String.trim_trailing(url, "/") <> "/#{prefix}_#{id}")
          |> Ecto.Repo.Supervisor.parse_url()
      end

    Keyword.merge(base, extra)
  end

  @doc "Creates the database described by `config`."
  def create!(config) do
    case @db do
      "sqlite" ->
        # Switch the new database to WAL mode once, up front. Otherwise every pool
        # connection races to change the journal mode and some fail with
        # "database is locked".
        {:ok, conn} = Exqlite.Sqlite3.open(config[:database])
        :ok = Exqlite.Sqlite3.execute(conn, "PRAGMA journal_mode=WAL")
        :ok = Exqlite.Sqlite3.close(conn)

      _server ->
        case adapter().storage_up(config) do
          :ok -> :ok
          {:error, reason} -> raise "could not create test database: #{inspect(reason)}"
        end
    end
  end

  @doc "Drops the database described by `config`. Best effort."
  def drop(config) do
    case @db do
      "sqlite" ->
        for suffix <- ["", "-shm", "-wal"], do: File.rm(config[:database] <> suffix)

      "postgres" ->
        # force_drop disconnects sessions a crashed test may have left behind.
        Ecto.Adapters.Postgres.storage_down(Keyword.put(config, :force_drop, true))

      "mysql" ->
        Ecto.Adapters.MyXQL.storage_down(config)
    end

    :ok
  end
end

defmodule BeamExport.Test.Repo do
  use Ecto.Repo,
    otp_app: :beam_export,
    adapter: BeamExport.Test.DB.adapter()
end

defmodule BeamExport.Test.PlainRepo do
  @moduledoc false
  # A repo with a regular (non-sandbox) connection pool and its own database, like a
  # production repo. Used for tests that must not disturb the shared sandbox, such
  # as tests that make DBConnection drop a connection. Seeded with 30 users.
  use Ecto.Repo,
    otp_app: :beam_export,
    adapter: BeamExport.Test.DB.adapter()
end

defmodule BeamExport.Test.Migration do
  @moduledoc false
  use Ecto.Migration

  def change do
    create table(:users) do
      add(:name, :string)
      add(:email, :string)
      add(:role, :string)

      timestamps()
    end

    create table(:posts) do
      add(:title, :string)
      add(:user_id, references(:users))

      timestamps()
    end
  end
end
