# BeamExport Roadmap

Planned milestones for upcoming releases. Priorities follow one rule: make the
existing CSV core dependable and pleasant for early adopters before widening the
surface area. Everything before 1.0 may still change; breaking changes are called
out in the [changelog](CHANGELOG.md).

---

## Release horizons

```text
v0.1.0 (released)        v0.2.0                   v0.3.0                   v0.4.0
┌────────────────────┐   ┌────────────────────┐   ┌────────────────────┐   ┌────────────────────┐
│ • CSV core         │   │ • Postgres in CI   │   │ • Format behaviour │   │ • Destination      │
│ • Ecto cursors     │──>│ • Dialyzer, Credo  │──>│ • NDJSON           │──>│   behaviour        │
│ • Plug staged /    │   │ • :bom, :columns   │   │ • Streaming XLSX   │   │ • S3-compatible    │
│   chunked          │   │ • Telemetry gaps   │   │ • MySQL in CI      │   │   multipart sink   │
│ • Hardened defaults│   │ • data_rows, guards│   │ • rows w/o header  │   │   (S3, R2, MinIO)  │
│                    │   │ • HexDocs guides   │   │                    │   │                    │
└────────────────────┘   └────────────────────┘   └────────────────────┘   └────────────────────┘
```

---

## v0.2.0: Hardening and ergonomics

### Goal

Close the gaps early users hit first, and verify the library against the
databases it is actually used with.

### Items

- [x] **PostgreSQL in CI.** Run the full suite against PostgreSQL as well as SQLite
  (`BEAM_EXPORT_TEST_DB=postgres`). Cursor, transaction and timeout behaviour is
  what the library promises, and SQLite cannot exercise it the way Postgres does.
- [x] **Current Elixir/OTP matrix.** Test the supported range up to the latest
  Elixir and OTP releases.
- [x] **Static analysis.** Dialyzer (cached PLTs), Credo and `mix hex.audit` /
  `mix deps.audit` in CI, with zero warnings enforced.
- [x] **`:bom` option.** Prefix the output with a UTF-8 byte order mark so Excel
  opens non-ASCII text correctly.
- [x] **`:columns` option.** Keep each header next to its value so the two cannot
  drift apart:
  ```elixir
  columns: [{"ID", :id}, {"Email Address", & &1.email}, {"Created", :inserted_at}]
  ```
- [x] **Telemetry for every path.** Emit export events from `to_stream/2` and
  `BeamExport.Plug.send_chunked_export/4`.
- [x] **`meta.data_rows`.** Report data rows separately from the header row. Plan to
  make `meta.rows` exclude the header in v0.3.0 (breaking, pre-1.0).
- [x] **Size guard.** `:max_export_rows` and `:max_export_bytes` fail the export
  with `BeamExport.LimitError` instead of filling the disk.
- [x] **Guides on HexDocs.** "Phoenix downloads", "Background exports with Oban",
  "Choosing staged vs chunked downloads".

MySQL in CI moved to v0.3.0.

---

## v0.3.0: Formats

Formats come before object storage: streaming XLSX has no workaround today, while
S3 already works by writing with `to_file/3` and uploading the file (see the Oban
guide). Formats also need no new dependencies.

### Also in this release

- [ ] **MySQL in CI.** Run the same suite against MySQL/MariaDB (`myxql`), next to
  SQLite and PostgreSQL.
- [ ] **`meta.rows` excludes the header row** (breaking, deprecated in v0.2.0). Use
  `meta.data_rows` in the meantime.

### Goal

Support formats beyond RFC 4180 CSV behind a `BeamExport.Format` behaviour.

- **NDJSON (`.ndjson` / `.jsonl`).** Cheap once the format behaviour exists. Use
  the built-in `JSON` module on Elixir 1.18+ with Jason as an optional fallback.
- **Streaming XLSX.** The most requested export format in business applications,
  and common Elixir libraries build the whole workbook in memory. A streaming
  writer with bounded memory sets BeamExport apart.

### Proposed API

```elixir
BeamExport.to_file({MyApp.Repo, query}, "exports/events.ndjson.gz",
  format: :ndjson,
  mapper: fn e -> %{id: e.id, type: e.type} end
)
```

---

## v0.4.0: Destinations and S3-compatible storage

### Goal

Stream exports directly to object storage (AWS S3, Cloudflare R2, MinIO, GCS via its
S3 API) without local disk. This is also the answer to staged downloads hitting
proxy timeouts: export in a background job, upload, then hand out a signed URL.

### Design

First extract a `BeamExport.Destination` behaviour that the existing file sink
implements, then add `BeamExport.Destination.S3` on top of it.

```text
DB cursor ──> CSV / gzip iodata ──> 5 MB part buffer ──> multipart upload parts
```

- **Client-agnostic.** Depend on a small upload behaviour (initiate, upload part,
  complete, abort) rather than on ExAws or Req directly; ship adapters as optional
  integrations.
- **Part sizes.** Every part except the last must be at least 5 MB; buffer iodata
  until that size is reached.
- **Abort on failure.** Any error calls `AbortMultipartUpload`, so failed exports do
  not leave billed, orphaned parts. The "never report a truncated export as
  successful" guarantee carries over.
- **Connection lifetime.** The database connection is held while reading and
  uploading; document the trade-off against staging to disk first.

### Proposed API

```elixir
{:ok, meta} =
  BeamExport.to_destination({MyApp.Repo, query},
    {BeamExport.Destination.S3, bucket: "exports", key: "users.csv.gz", client: MyApp.S3},
    compress: :gzip,
    columns: [{"ID", :id}, {"Email", :email}]
  )
```

---

## Later / on demand

- **Oban helpers.** Start with the v0.2.0 guide. Add a small helper module only if
  users keep writing the same worker code; avoid owning job state, webhooks or
  notifications that Oban and the application already handle.
- **Progress reporting.** Telemetry chunk events already enable LiveView progress
  bars; document the pattern before adding API.
- **Parquet.** Would require Explorer (a large native dependency). Consider only as
  a separate optional integration if there is demand.
