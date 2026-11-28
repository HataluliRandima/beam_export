# Background exports with Oban

Large exports do not belong in a web request: proxies time out, users close tabs,
and every in-flight export holds a database connection. This guide runs exports in
[Oban](https://hexdocs.pm/oban) jobs with `BeamExport.to_file/3`.

BeamExport has no Oban dependency. Everything below is plain application code.

## A dedicated queue caps concurrency

Each export holds one database connection while it reads rows. Give exports their
own queue with a small limit, well below your Ecto `pool_size`:

```elixir
# config/config.exs
config :my_app, Oban,
  repo: MyApp.Repo,
  queues: [default: 10, exports: 2]
```

## The worker

```elixir
defmodule MyApp.Workers.UserExport do
  use Oban.Worker, queue: :exports, max_attempts: 3

  import Ecto.Query

  @impl Oban.Worker
  def perform(%Oban.Job{id: job_id, args: %{"organization_id" => org_id, "user_id" => user_id}}) do
    query = from(u in MyApp.Accounts.User, where: u.organization_id == ^org_id, order_by: u.id)
    path = Path.join(export_dir(), "users-#{org_id}-#{job_id}.csv.gz")

    case BeamExport.to_file({MyApp.Repo, query}, path,
           columns: [{"ID", :id}, {"Name", :name}, {"Email", :email}],
           max_export_rows: 5_000_000
         ) do
      {:ok, %{data_rows: rows}} ->
        MyApp.Exports.notify_ready(user_id, path, rows)
        :ok

      {:error, %BeamExport.LimitError{} = error} ->
        # Retrying will not make the export smaller.
        {:cancel, Exception.message(error)}

      {:error, error} ->
        # Database hiccups, full disks and similar are worth retrying.
        {:error, error}
    end
  end

  defp export_dir, do: Application.fetch_env!(:my_app, :export_dir)
end
```

Enqueue it from a controller or LiveView:

```elixir
%{organization_id: org.id, user_id: current_user.id}
|> MyApp.Workers.UserExport.new()
|> Oban.insert()
```

Notes:

* **The `.gz` extension turns on gzip**, which usually shrinks CSV files 5 to 10
  times.
* **Writes are atomic.** A retried job never sees, and never serves, a half-written
  file from an earlier attempt: the file appears only once it is complete.
* **Return values map onto Oban's.** `{:cancel, reason}` stops retries for errors
  that will not go away; `{:error, reason}` lets Oban retry with backoff.
* **Include the job id in the path** so concurrent exports for the same
  organization do not overwrite each other.

## Serving the file

Never write exports under `priv/static`, which is publicly served. Serve them from a
controller that checks the user may download that file:

```elixir
def download(conn, %{"id" => id}) do
  export = MyApp.Exports.get_for_user!(conn.assigns.current_user, id)

  conn
  |> put_resp_content_type("application/gzip")
  |> put_resp_header("content-disposition", ~s(attachment; filename="users.csv.gz"))
  |> send_file(200, export.path)
end
```

Delete old exports on a schedule, for example with an `Oban.Plugins.Cron` job that
removes files older than a day.

## Progress updates

Telemetry handlers run in the process doing the export, which is the Oban job
process. A handler can therefore find out which job an event belongs to through the
process dictionary:

```elixir
# In perform/1, before calling BeamExport:
Process.put(:export_job, %{id: job_id, user_id: user_id})

# Attached once, at application start:
:telemetry.attach(
  "export-progress",
  [:beam_export, :export, :chunk],
  &MyApp.Exports.handle_chunk/4,
  nil
)

# In MyApp.Exports:
def handle_chunk(_event, %{rows: rows}, _metadata, _config) do
  case Process.get(:export_job) do
    %{id: id, user_id: user_id} = job ->
      done = Map.get(job, :rows, 0) + rows
      Process.put(:export_job, Map.put(job, :rows, done))
      Phoenix.PubSub.broadcast(MyApp.PubSub, "exports:#{user_id}", {:export_progress, id, done})

    nil ->
      :ok
  end
end
```

A LiveView subscribed to `"exports:#{user_id}"` can then show a live row count.
Broadcasting on every chunk is fine for the default `chunk_size: 500`; throttle it
if you lower the chunk size.
