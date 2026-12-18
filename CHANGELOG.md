# Changelog

All notable changes to `beam_export` will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.2.0] - 2026-11-28

### Added

- `:columns` option: a list of `{header, key_or_function}` tuples (or bare atom
  keys) that keeps each column title next to the value it describes. Replaces
  `:headers` + `:mapper` and cannot be combined with them. A key that is not a
  struct field raises `BeamExport.EncodeError` instead of exporting a blank column;
  a raising column function is a `BeamExport.MappingError` with the new `:column`
  field.
- `:bom` option for every export function: start the output with a UTF-8 byte order
  mark so Excel opens non-ASCII text correctly. Off by default. The BOM is counted
  in `:bytes` but not in `:rows`, and is emitted as its own chunk (with `rows: 0`
  in `[:beam_export, :export, :chunk]` telemetry).
- `:max_export_rows` and `:max_export_bytes` options. An export that exceeds them
  fails with the new `BeamExport.LimitError` instead of being truncated. The row
  limit reads at most one record past the limit; the byte limit (uncompressed) is
  checked before each chunk is written or handed to a stream consumer.
- `meta.data_rows` from `to_file/3` and `to_iodata/2`, and a `data_rows`
  measurement on `[:beam_export, :export, :stop]`: the number of records, without
  the header row.
- Telemetry for `to_stream/2` (`destination: :stream`) and
  `BeamExport.Plug.send_chunked_export/4` (`destination: :chunked`). Streams emit
  `:start` when consumption begins.
- `halted` metadata on `[:beam_export, :export, :stop]`: `true` when a stream
  consumer stopped early (for example a client that disconnected from a chunked
  download), so the export is incomplete. Always `false` for files and iodata.
- Guides: "Phoenix downloads", "Background exports with Oban" and "Choosing staged
  vs chunked downloads".

### Changed

- **Elixir 1.17 or later is required** (was 1.15). Current releases of the test
  dependencies no longer build on older versions, so they could not be tested.
- `[:beam_export, :export, :exception]` metadata may now have `kind: :exit` or
  `kind: :throw` (from streams); `reason` is an exception when `kind` is `:error`.
  Exit and throw values are reduced to an atom or the atom tag of a tuple (for
  example `{:timeout, :redacted}`), because they can carry record data.

### Deprecated

- `meta.rows` and the `rows` telemetry measurement include the header row. Use
  `data_rows` for record counts; `rows` is planned to exclude the header in v0.3.0.

### Internal

- The test suite also runs against PostgreSQL (`BEAM_EXPORT_TEST_DB=postgres`), and
  CI tests PostgreSQL plus Elixir 1.17 to 1.19 on OTP 26 to 28.
- CI runs Credo, Dialyzer, `mix hex.audit` and `mix deps.audit`.
- Development lock file updated to patched `db_connection` and `plug` releases
  (security advisories EEF-CVE-2026-133555 and EEF-CVE-2026-120287). Library
  requirements are unchanged; applications should update these dependencies in
  their own lock files.

## [0.1.0] - 2026-11-07

First public release.

### Added

- **Exports** from any `Enumerable` or `{Repo, queryable}` Ecto source:
  - `BeamExport.to_file/3`: atomic file writes (temporary file, `fsync`, rename),
    optional streaming gzip (`compress: true` or a `.gz` path), files created with
    mode `0600` (`:file_mode`).
  - `BeamExport.to_iodata/2`: in-memory exports for small datasets.
  - `BeamExport.to_stream/2`: lazy stream of CSV `iodata` chunks.
- **Plug/Phoenix downloads** (`BeamExport.Plug`, requires `:plug`):
  - `send_staged_export/4` writes the export to a private (`0700`) temporary
    directory, releases the database connection, then serves the file with
    `send_file`. Temporary files are removed when the request process exits.
  - `send_chunked_export/4` streams with chunked transfer encoding and stops reading
    the source when the client disconnects.
- **CSV encoding**: RFC 4180 quoting, custom separators, `"\r\n"` or `"\n"` line
  terminators. Exact floats (`Float.to_string/1`), decimals in plain notation,
  ISO 8601 dates and times, tuple rows (Ecto `select: {...}`), and map/struct records
  read by `:headers`.
- **Formula injection protection**, enabled by default (`sanitize_formulas: true`),
  following the OWASP recommendation.
- **Ecto integration**: cursor streaming with `:max_rows` batches; eager rejection of
  preloads (`BeamExport.PreloadError`); reuses the caller's transaction when there is
  one; uses `Repo.transact/2` on Ecto 3.13+ and `Repo.transaction/2` before.
- **Errors**: `BeamExport.MappingError`, `BeamExport.EncodeError`,
  `BeamExport.TimeoutError`, `BeamExport.ExportError`, `BeamExport.PreloadError`.
  Record contents are redacted by default (`:include_record_in_errors` opts in).
- **Option validation**: unknown options and invalid values raise `ArgumentError`.
- **Telemetry**: `[:beam_export, :export, :start | :chunk | :stop | :exception]`
  events from `to_file/3` and `to_iodata/2`. Exception metadata is always redacted.

### Behaviour notes

These describe guarantees that a pre-release audit found missing in earlier
development snapshots:

- An export that does not complete is never reported as successful. This covers
  stalled consumers (`:consumer_timeout`), unresponsive databases (`:batch_timeout`),
  failed commits, crashed workers, and write errors reported only when a file is
  closed (for example a full disk).
- A failed export never deletes a file it did not create or truncate, and never
  deletes non-regular files.
- `meta.rows` counts the header row.
