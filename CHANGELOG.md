# Changelog

All notable changes to `beam_export` will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.3.1] - 2026-12-18

### Fixed

- Compiling BeamExport without the optional `decimal` dependency (for example in
  a project that does not use Ecto) no longer prints an "unused alias Formatter"
  warning.

### Internal

- CI compiles BeamExport as a dependency with several combinations of optional
  dependencies and fails on any warning (`.github/scripts/check-optional-deps.sh`).

## [0.3.0] - 2026-12-18

### Added

- **XLSX exports** (`format: :xlsx`, or a `.xlsx` path or download filename),
  written as a stream with bounded memory by the optional
  [`exceed`](https://hex.pm/packages/exceed) dependency. Numbers, booleans and
  dates are typed cells; text is never evaluated as a formula. Values Excel cannot
  store (control characters, text over 32,767 characters, a `DateTime` outside UTC,
  more than 1,048,575 records) fail the export instead of producing a file Excel
  refuses to open. Integers longer than Excel's 15 significant digits (IDs, for
  example) are written as text so no digit is lost, and `_xHHHH_` sequences in text
  are escaped so Excel does not decode them. Needs `:headers` or `:columns`. New
  `:sheet_name` option, checked against Excel's rules for sheet names.
- **NDJSON exports** (`format: :ndjson`, or a `.ndjson` / `.jsonl` path, optionally
  gzipped): one JSON object per record keyed by the column titles, or an array
  without titles. Lists and maps become nested JSON; decimals become strings.
  No new dependency.
- `:format` option (`:csv`, `:ndjson`, `:xlsx`). By default the format follows the
  file or download extension, and `BeamExport.Plug` sets the matching content type.
- `BeamExport.EncodeError` reasons `{:invalid_text, description}` and
  `{:wrong_field_count, expected, actual}`; `BeamExport.LimitError` limit
  `:xlsx_rows`.
- Telemetry `format` metadata reports the actual format.

### Changed (breaking)

- `meta.rows` from `to_file/3` and `to_iodata/2`, and the `rows` measurement of
  `[:beam_export, :export, :stop]`, now count records only, not the header row
  (deprecated in v0.2.0). `data_rows` is kept and equals `rows`. The header chunk
  of `[:beam_export, :export, :chunk]` now reports `rows: 0`. If you used
  `meta.rows - 1` to count records, use `meta.rows`.
- `:separator`, `:line_terminator` and `bom: true` raise `ArgumentError` for formats
  other than CSV. Existing CSV exports are unaffected.
- `BeamExport.EncodeError` messages say "as a field" instead of "as a CSV field".

### Fixed

- `LICENSE` now contains the unmodified Apache License 2.0 text. The copy shipped
  in earlier releases was altered: its limitation-of-liability clause (Section 8)
  said "exemplary damages" where the license says "consequential damages", and the
  appendix was missing. The package was always intended to be, and is now,
  licensed under the standard Apache License 2.0.

### Internal

- The test suite runs against MySQL too (`BEAM_EXPORT_TEST_DB=mysql`); CI tests
  SQLite on Elixir 1.17 to 1.19, and PostgreSQL and MySQL on the oldest and newest.
- Slow tests are tagged `:slow` and run in one CI job (`mix test --include slow`).
- Development lock file updated to patched `decimal` 3.2.1, `nimble_csv` 1.3.1,
  `postgrex` 0.23.1 and `yaml_elixir` 2.13.1 (security advisories
  EEF-CVE-2026-137152, EEF-CVE-2026-143855, EEF-CVE-2026-151446,
  EEF-CVE-2026-139965 and EEF-CVE-2026-140436). BeamExport does not call
  `Decimal.parse/1`; applications should still update `decimal` in their own lock
  files.

## [0.2.0] - unreleased (included in 0.3.0)

Never published to Hex on its own: these changes first shipped in 0.3.0. They are
listed separately so the step from 0.1.0 stays readable.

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
