# Phoenix downloads

This guide shows how to let users download a CSV export from a Phoenix controller
without exhausting your database connection pool.

## The recommended controller

```elixir
defmodule MyAppWeb.UserExportController do
  use MyAppWeb, :controller
  import Ecto.Query

  def index(conn, _params) do
    query =
      from(u in MyApp.Accounts.User,
        where: u.organization_id == ^conn.assigns.current_user.organization_id,
        order_by: u.id
      )

    BeamExport.Plug.send_staged_export(conn, "users.csv", {MyApp.Repo, query},
      columns: [
        {"ID", :id},
        {"Name", :name},
        {"Email", :email},
        {"Signed up", :inserted_at}
      ],
      bom: true,
      max_export_rows: 100_000
    )
  end
end
```

What happens on each request:

1. A private `0700` directory is created under `System.tmp_dir!()` (or `:tmp_dir`).
2. The query is streamed with a database cursor and written to a `0600` file in that
   directory. One pool connection is held while rows are read.
3. The transaction commits and the connection returns to the pool.
4. The file is sent with `sendfile`. A slow client holds no database connection.
5. The directory is removed when the request process exits.

If the export fails (a mapping error, a limit, a database error), the function
raises `BeamExport.ExportError` before any response is sent, so Phoenix renders its
usual 500 page. The original error is in `error.reason`.

## Choosing the options

* **`:columns`** keeps column titles next to the values. A misspelled struct field
  raises instead of exporting a blank column.
* **`bom: true`** makes Excel read non-ASCII text (accents, CJK, emoji) correctly
  when the file is double-clicked. Leave it off for files read by programs.
* **`:max_export_rows` / `:max_export_bytes`** protect the endpoint when users can
  choose what to export. An export over the limit fails with
  `BeamExport.LimitError`; it is never silently truncated.
* **Formula sanitization** is on by default: text such as `=HYPERLINK(...)` is
  prefixed with `'` so spreadsheets display it instead of evaluating it.

## Excel downloads

Name the download `.xlsx` and add the optional `{:exceed, "~> 0.7"}` dependency:

```elixir
BeamExport.Plug.send_staged_export(conn, "users.xlsx", {MyApp.Repo, query},
  columns: [{"ID", :id}, {"Name", :name}, {"Signed up", :inserted_at}],
  sheet_name: "Users",
  max_export_rows: 100_000
)
```

Users get a real workbook: numbers, booleans and dates are typed cells, and text is
never evaluated as a formula. XLSX is about 3 to 4 times slower to write than CSV,
so keep `:max_export_rows` modest for request-time downloads and move bigger
workbooks to a background job. `bom:` and `:separator` are CSV options and raise if
given here.

## Handling failures yourself

To show a friendly message instead of a 500, rescue `BeamExport.ExportError`:

```elixir
def index(conn, params) do
  BeamExport.Plug.send_staged_export(conn, "users.csv", {MyApp.Repo, query(params)},
    columns: [:id, :email],
    max_export_rows: 100_000
  )
rescue
  error in BeamExport.ExportError ->
    case error.reason do
      %BeamExport.LimitError{} ->
        conn
        |> put_flash(:error, "That export is too large. Narrow the filters and try again.")
        |> redirect(to: ~p"/users")

      _other ->
        reraise error, __STACKTRACE__
    end
end
```

## Security checklist

* **Authorize** the export like any other page that shows the same data. Scope the
  query to what the current user may see.
* **Rate limit** export endpoints. Each in-flight export holds one database
  connection while it reads rows, so many concurrent exports can starve the rest of
  the application.
* **Never pass user input** as `:tmp_dir` or as a file path. The download filename
  is sanitized and never influences where the temporary file is written.
* **Mind the disk.** Staged exports need room in the temporary directory for every
  concurrent export. In containers, `/tmp` may be RAM-backed.

## When exports are too big for a request

A staged download blocks until the whole file is written, so very large exports
can hit proxy or load balancer timeouts (often 30 to 60 seconds). Move those to a
background job and send the user a link when the file is ready; see
[Background exports with Oban](background-exports-oban.md).

## Observability

Every export emits `:telemetry` events. Staged downloads report
`destination: :file`; see `BeamExport.Telemetry`:

```elixir
defmodule MyApp.ExportLogger do
  require Logger

  def attach do
    :telemetry.attach("log-exports", [:beam_export, :export, :stop], &__MODULE__.handle_event/4, nil)
  end

  def handle_event(_event, %{duration: duration, data_rows: rows}, metadata, _config) do
    ms = System.convert_time_unit(duration, :native, :millisecond)
    Logger.info("export to #{metadata.destination}: #{rows} rows in #{ms} ms")
  end
end
```

Call `MyApp.ExportLogger.attach()` once, for example in `MyApp.Application.start/2`.
