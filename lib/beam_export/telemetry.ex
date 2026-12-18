defmodule BeamExport.Telemetry do
  @moduledoc """
  `:telemetry` events emitted by BeamExport.

  Every export function emits events. The `:destination` metadata tells them apart:

  | Function | `:destination` |
  |---|---|
  | `BeamExport.to_file/3`, `BeamExport.Plug.send_staged_export/4` | `:file` |
  | `BeamExport.to_iodata/2` | `:iodata` |
  | `BeamExport.to_stream/2` | `:stream` |
  | `BeamExport.Plug.send_chunked_export/4` | `:chunked` |

  `format` is `:csv`, `:ndjson` or `:xlsx`. For XLSX, `:chunk` events carry pieces of
  the zip file, so their `rows` can be 0 while the writer buffers.

  Handlers run synchronously in the process performing the export (for streams, the
  process consuming the stream). Streams emit `:start` when consumption begins, not
  when `to_stream/2` is called.

    * `[:beam_export, :export, :start]` - an export begins (after option validation).
      * Measurements: `%{system_time: integer()}`
      * Metadata: `%{destination: destination, format: format}`
    * `[:beam_export, :export, :chunk]` - a chunk was written (`:file`) or handed to
      the consumer (`:stream`, `:chunked`). Not emitted for `:iodata`.
      * Measurements: `%{rows: integer(), bytes: integer()}` - `bytes` are uncompressed
      * Metadata: `%{destination: destination}`
    * `[:beam_export, :export, :stop]` - the export ended without an error.
      * Measurements: `%{duration: integer(), rows: integer(), data_rows: integer(),
        bytes: integer()}`. `duration` is in `:native` time units (convert with
        `System.convert_time_unit/3`), `rows` counts records (not the header row),
        `data_rows` equals `rows` (kept for compatibility with v0.2), and `bytes` is
        the size on disk for `:file` (compressed size for gzip files), otherwise the
        bytes produced.
      * Metadata: `%{destination: destination, format: format, halted: boolean()}`.
        `halted` is `true` when the consumer stopped a stream before its end (for
        example `Enum.take/2`, or a client that disconnected from a chunked
        download): the export is then incomplete. It is always `false` for `:file`
        and `:iodata`.
    * `[:beam_export, :export, :exception]` - the export failed.
      * Measurements: `%{duration: integer()}` (`:native` time units)
      * Metadata: `%{destination: destination, kind: :error | :exit | :throw,
        reason: term(), stacktrace: list(), format: format}`. `reason` is an exception
        when `kind` is `:error`. For `:exit` and `:throw` (from streams), only an
        atom reason or the atom tag of a tuple is kept, for example
        `{:timeout, :redacted}`: their values can carry record data.

  Exception metadata never contains record contents: `BeamExport.MappingError`s are
  always redacted (even with `include_record_in_errors: true`), and stacktrace
  entries carry arities instead of arguments. Exceptions raised by your own source or
  database driver are passed through unchanged.
  """

  @prefix [:beam_export, :export]

  @doc false
  def start(destination, opts) do
    :telemetry.execute(
      @prefix ++ [:start],
      %{system_time: System.system_time()},
      %{
        destination: destination,
        format: Keyword.get(opts, :format, :csv)
      }
    )
  end

  @doc false
  def chunk(destination, rows, bytes, _opts) do
    :telemetry.execute(
      @prefix ++ [:chunk],
      %{rows: rows, bytes: bytes},
      %{destination: destination}
    )
  end

  @doc false
  def stop(destination, meta, opts, halted? \\ false) do
    :telemetry.execute(
      @prefix ++ [:stop],
      Map.take(meta, [:duration, :rows, :data_rows, :bytes]),
      %{
        destination: destination,
        format: Keyword.get(opts, :format, :csv),
        halted: halted?
      }
    )
  end

  @doc false
  def exception(destination, start_time, error, stacktrace, opts) do
    exception(destination, start_time, :error, error, stacktrace, opts)
  end

  @doc false
  def exception(destination, start_time, kind, reason, stacktrace, opts) do
    duration = System.monotonic_time() - start_time

    :telemetry.execute(
      @prefix ++ [:exception],
      %{duration: duration},
      %{
        destination: destination,
        kind: kind,
        reason: sanitize_reason(kind, reason),
        stacktrace: BeamExport.Errors.redact_stacktrace(stacktrace),
        format: Keyword.get(opts, :format, :csv)
      }
    )
  end

  # Mapping errors are always redacted here, even when `include_record_in_errors: true`
  # was given: that option is for the returned/raised error, not for telemetry
  # handlers, which typically forward to logs and APM tools.
  defp sanitize_reason(:error, %BeamExport.MappingError{} = err),
    do: BeamExport.MappingError.redact(err)

  defp sanitize_reason(:error, other), do: other

  # Exit and throw values are arbitrary terms and can carry record data, for example
  # the arguments of a GenServer.call that timed out inside a mapper
  # ({:timeout, {GenServer, :call, [server, {:lookup, email}, 5000]}}). Only an atom
  # reason, or the atom tag of a tuple, is kept.
  defp sanitize_reason(_kind, reason) when is_atom(reason), do: reason

  defp sanitize_reason(_kind, reason)
       when is_tuple(reason) and tuple_size(reason) > 0 and is_atom(elem(reason, 0)),
       do: {elem(reason, 0), :redacted}

  defp sanitize_reason(_kind, _reason), do: :redacted
end
