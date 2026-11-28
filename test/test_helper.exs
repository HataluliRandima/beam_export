# Each test run gets its own database so that runs (and leftovers from earlier
# runs) can never interfere with each other. See BeamExport.Test.DB for how to
# choose between SQLite (default) and PostgreSQL.
alias BeamExport.Test.DB

db_config =
  DB.config("beam_export_test",
    pool: Ecto.Adapters.SQL.Sandbox,
    pool_size: 4,
    log: false
  )

db_config =
  if DB.sqlite?(), do: Keyword.put(db_config, :busy_timeout, 10_000), else: db_config

DB.create!(db_config)
Application.put_env(:beam_export, BeamExport.Test.Repo, db_config)

{:ok, _} = BeamExport.Test.Repo.start_link()
Ecto.Adapters.SQL.Sandbox.mode(BeamExport.Test.Repo, :auto)
Ecto.Migrator.up(BeamExport.Test.Repo, 1, BeamExport.Test.Migration, log: false)
Ecto.Adapters.SQL.Sandbox.mode(BeamExport.Test.Repo, :manual)

# Not ExUnit.after_suite/1: that runs after every --repeat-until-failure iteration.
System.at_exit(fn _status -> DB.drop(db_config) end)

# Disk-full tests write to /dev/full, which only exists on Linux.
# Slow tests (for example a full 1,048,576-row worksheet) run with --include slow.
exclude = if File.exists?("/dev/full"), do: [:slow], else: [:slow, :requires_dev_full]
exclude = if DB.sqlite?(), do: [:postgres_only | exclude], else: [:sqlite_only | exclude]

IO.puts("Running tests against #{DB.name()}")
ExUnit.start(exclude: exclude)
