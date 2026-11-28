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
  if DB.postgres?(), do: db_config, else: Keyword.put(db_config, :busy_timeout, 10_000)

DB.create!(db_config)
Application.put_env(:beam_export, BeamExport.Test.Repo, db_config)

{:ok, _} = BeamExport.Test.Repo.start_link()
Ecto.Adapters.SQL.Sandbox.mode(BeamExport.Test.Repo, :auto)
Ecto.Migrator.up(BeamExport.Test.Repo, 1, BeamExport.Test.Migration, log: false)
Ecto.Adapters.SQL.Sandbox.mode(BeamExport.Test.Repo, :manual)

# Not ExUnit.after_suite/1: that runs after every --repeat-until-failure iteration.
System.at_exit(fn _status -> DB.drop(db_config) end)

# Disk-full tests write to /dev/full, which only exists on Linux.
exclude = if File.exists?("/dev/full"), do: [], else: [:requires_dev_full]
exclude = if DB.postgres?(), do: [:sqlite_only | exclude], else: [:postgres_only | exclude]

IO.puts("Running tests against #{DB.name()}")
ExUnit.start(exclude: exclude)
