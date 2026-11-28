defmodule BeamExport.Stream do
  @moduledoc false
  # Builds the lazy, memory-bounded CSV pipeline shared by every sink:
  #
  #   source -> records -> field lists -> encoded rows -> chunks of `:chunk_size` rows
  #
  # Records become field lists as follows:
  #
  #   * with `:columns`: one value per column, read by key (maps and structs) or
  #     computed by the column's function
  #   * with a `:mapper`: its return value (a list, or a tuple converted to a list);
  #     anything else raises BeamExport.MappingError
  #   * lists are used as-is; tuples (e.g. Ecto `select: {u.id, u.name}`) become lists
  #   * maps and structs are read by `:headers` (atom keys, or strings naming
  #     existing atom keys); a header missing from a struct raises, and a map
  #     row matching none of the headers raises, instead of emitting blank columns
  #   * anything else raises BeamExport.EncodeError

  alias BeamExport.CSV.Encoder
  alias BeamExport.{EncodeError, Errors, LimitError, MappingError, Telemetry}

  @default_chunk_size 500

  # UTF-8 byte order mark. Excel needs it to read a CSV file as UTF-8.
  @utf8_bom <<0xEF, 0xBB, 0xBF>>

  @doc """
  Builds a stream of `{:chunk, row_count, iodata}` tuples. `row_count` counts
  logical rows (records), so it stays exact when fields contain line breaks.

  With `bom: true` the first chunk is the UTF-8 byte order mark, with a
  `row_count` of 0. It is emitted even when the export has no rows.
  """
  @spec build_with_counts(Enumerable.t() | {module(), Ecto.Queryable.t()}, keyword()) ::
          Enumerable.t()
  def build_with_counts(source, opts \\ []) do
    source
    |> BeamExport.Ecto.rows(opts)
    |> build_enumerable_counts_stream(opts)
  end

  @doc "The number of header rows (0 or 1) an export with these options writes."
  @spec header_rows(keyword()) :: 0 | 1
  def header_rows(opts) do
    case {Keyword.get(opts, :columns), Keyword.get(opts, :headers)} do
      {[_ | _], _} -> 1
      {_, [_ | _]} -> 1
      _ -> 0
    end
  end

  @doc "Builds a lazy stream of iodata chunks."
  @spec build(Enumerable.t() | {module(), Ecto.Queryable.t()}, keyword()) :: Enumerable.t()
  def build(source, opts \\ []) do
    source
    |> build_with_counts(opts)
    |> Stream.map(fn {:chunk, _count, iodata} -> iodata end)
  end

  @doc """
  Like `build/2`, but emits `BeamExport.Telemetry` events for `destination` while
  the stream is consumed. The source is validated eagerly, like `build/2`.
  """
  @spec build_instrumented(Enumerable.t() | {module(), Ecto.Queryable.t()}, keyword(), atom()) ::
          Enumerable.t()
  def build_instrumented(source, opts, destination) do
    inner = build_with_counts(source, opts)
    fn acc, fun -> instrumented_reduce(inner, acc, fun, destination, opts) end
  end

  # A hand-written Enumerable reduce (rather than Stream.transform/5) so that a
  # consumer halting early, an error and normal completion can be told apart, and so
  # that suspension (e.g. Stream.zip/2) keeps working.
  #
  # Whether the consumer stopped early is tracked in the accumulator rather than
  # taken from the `:done` / `:halted` result: some streams (e.g. Stream.concat/2)
  # return `:halted` even when they ran to the end.
  defp instrumented_reduce(inner, {tag, acc}, fun, destination, opts) do
    start_time = System.monotonic_time()
    Telemetry.start(destination, opts)

    step = fn {:chunk, rows, iodata}, {acc, rows_acc, bytes_acc, _halted?} ->
      bytes = IO.iodata_length(iodata)
      Telemetry.chunk(destination, rows, bytes, opts)
      {tag, acc} = fun.(iodata, acc)
      {tag, {acc, rows_acc + rows, bytes_acc + bytes, tag == :halt}}
    end

    run_instrumented(
      fn -> Enumerable.reduce(inner, {tag, {acc, 0, 0, tag == :halt}}, step) end,
      {destination, start_time, opts}
    )
  end

  defp run_instrumented(reduce, span) do
    reduce
    |> reduce_reporting_errors(span)
    |> finish_span(span)
  end

  defp reduce_reporting_errors(reduce, {destination, start_time, opts}) do
    reduce.()
  catch
    kind, reason ->
      stacktrace = __STACKTRACE__
      normalized = Exception.normalize(kind, reason, stacktrace)
      Telemetry.exception(destination, start_time, kind, normalized, stacktrace, opts)
      # Re-raise the original reason: callers may match on raw Erlang errors.
      :erlang.raise(kind, reason, stacktrace)
  end

  defp finish_span({done, {acc, rows, bytes, halted?}}, span) when done in [:done, :halted] do
    stop_span(span, rows, bytes, halted?)
    {done, acc}
  end

  defp finish_span({:suspended, {acc, rows, bytes, _halted?}, continuation}, span) do
    {:suspended, acc, &resume_instrumented(continuation, &1, rows, bytes, span)}
  end

  defp resume_instrumented(continuation, {tag, acc}, rows, bytes, span) do
    run_instrumented(fn -> continuation.({tag, {acc, rows, bytes, tag == :halt}}) end, span)
  end

  defp stop_span({destination, start_time, opts}, rows, bytes, halted?) do
    duration = System.monotonic_time() - start_time

    meta = %{
      duration: duration,
      rows: rows,
      data_rows: max(rows - header_rows(opts), 0),
      bytes: bytes
    }

    Telemetry.stop(destination, meta, opts, halted?)
  end

  defp build_enumerable_counts_stream(enumerable, opts) do
    chunk_size = Keyword.get(opts, :chunk_size, @default_chunk_size)
    ctx = Encoder.context(opts)
    {headers, to_fields} = record_shape(opts)

    data_stream =
      enumerable
      |> Stream.with_index(1)
      |> limit_rows(Keyword.get(opts, :max_export_rows))
      |> Stream.map(fn {record, row} -> encode_record(to_fields.(record, row), row, ctx) end)
      |> Stream.chunk_every(chunk_size)
      |> Stream.map(fn rows -> {:chunk, length(rows), rows} end)

    prefix =
      case headers do
        headers when headers in [nil, []] -> []
        headers -> [{:chunk, 1, encode_header(headers, ctx)}]
      end

    prefix =
      if Keyword.get(opts, :bom, false), do: [{:chunk, 0, @utf8_bom} | prefix], else: prefix

    stream =
      case prefix do
        [] -> data_stream
        prefix -> Stream.concat(prefix, data_stream)
      end

    limit_bytes(stream, Keyword.get(opts, :max_export_bytes))
  end

  # Fails on the first record past the limit, before mapping it, so at most one
  # extra record is read from the source.
  defp limit_rows(stream, max) when max in [nil, :infinity], do: stream

  defp limit_rows(stream, max) do
    Stream.each(stream, fn
      {_record, row} when row > max -> raise LimitError, limit: :max_export_rows, value: max
      _ -> :ok
    end)
  end

  # Checked before a chunk is emitted, so no consumer ever receives bytes past the limit.
  defp limit_bytes(stream, max) when max in [nil, :infinity], do: stream

  defp limit_bytes(stream, max) do
    Stream.transform(stream, 0, fn {:chunk, _rows, iodata} = chunk, total ->
      total = total + IO.iodata_length(iodata)

      if total > max do
        raise LimitError, limit: :max_export_bytes, value: max
      end

      {[chunk], total}
    end)
  end

  defp encode_header(headers, ctx) do
    Encoder.encode_fields(headers, ctx)
  end

  defp encode_record(fields, row, ctx) do
    Encoder.encode_fields(fields, ctx)
  rescue
    e in EncodeError -> reraise %{e | row: row}, __STACKTRACE__
  end

  ## Record -> field list

  # Returns the header row and the function turning a record into its fields.
  defp record_shape(opts) do
    include? = Keyword.get(opts, :include_record_in_errors, false)

    case Keyword.get(opts, :columns) do
      nil ->
        headers = Keyword.get(opts, :headers)
        {headers, fields_fun(Keyword.get(opts, :mapper), headers, include?)}

      columns ->
        columns = Enum.map(columns, &normalize_column/1)
        {Enum.map(columns, &elem(&1, 0)), columns_fun(columns, include?)}
    end
  end

  defp normalize_column(key) when is_atom(key), do: {key, key}
  defp normalize_column({_header, _accessor} = column), do: column

  defp columns_fun(columns, include?) do
    accessors =
      columns
      |> Enum.with_index(1)
      |> Enum.map(fn {{_header, accessor}, column} -> {column, accessor} end)

    keys = for {_column, accessor} <- accessors, not is_function(accessor), do: accessor

    fn record, row -> column_fields(record, row, accessors, keys, include?) end
  end

  defp column_fields(record, row, _accessors, [_ | _], _include?) when not is_map(record) do
    raise EncodeError, reason: {:not_a_map, BeamExport.Ecto.type_name(record)}, row: row
  end

  defp column_fields(record, row, accessors, keys, include?) do
    {values, matched?} =
      Enum.map_reduce(accessors, false, fn
        {column, fun}, matched? when is_function(fun, 1) ->
          {call_column(fun, record, row, column, include?), matched?}

        {column, key}, matched? ->
          case fetch_column(record, key, row, column) do
            {:ok, value} -> {value, true}
            # Plain maps may be sparse: a missing key is an empty field...
            :error -> {nil, matched?}
          end
      end)

    # ...but a map matching none of the keys is a column/key mismatch.
    if keys != [] and not matched? do
      raise EncodeError, reason: {:no_matching_columns, keys}, row: row
    end

    values
  end

  defp fetch_column(%module{} = struct, key, row, column) do
    case Map.fetch(struct, key) do
      {:ok, value} ->
        {:ok, value}

      :error ->
        raise EncodeError,
          reason: {:unknown_column_key, key, module},
          row: row,
          column: column
    end
  end

  defp fetch_column(map, key, _row, _column), do: Map.fetch(map, key)

  defp call_column(fun, record, row, column, include?) do
    fun.(record)
  rescue
    e -> reraise_mapping_error(e, __STACKTRACE__, record, row, column, include?)
  end

  defp fields_fun(mapper, _headers, include?) when is_function(mapper, 1) do
    fn record, row -> map_record(record, row, mapper, include?) end
  end

  defp fields_fun(nil, headers, _include?) do
    keys = resolve_header_keys(headers || [])
    fn record, row -> record_fields(record, row, headers, keys) end
  end

  defp map_record(record, row, mapper, include?) do
    result =
      try do
        mapper.(record)
      rescue
        e -> reraise_mapping_error(e, __STACKTRACE__, record, row, nil, include?)
      end

    case result do
      fields when is_list(fields) ->
        fields

      fields when is_tuple(fields) ->
        Tuple.to_list(fields)

      other ->
        raise MappingError,
          row: row,
          reason: {:invalid_return, BeamExport.Ecto.type_name(other)},
          include_record: include?,
          record: record
    end
  end

  @spec reraise_mapping_error(
          Exception.t(),
          Exception.stacktrace(),
          term(),
          pos_integer(),
          pos_integer() | nil,
          boolean()
        ) :: no_return()
  defp reraise_mapping_error(e, stacktrace, record, row, column, include?) do
    error =
      MappingError.exception(
        row: row,
        column: column,
        reason: {:exception, e.__struct__},
        detail: Errors.safe_detail(e),
        include_record: include?,
        record: record,
        original_error: e
      )

    # The stacktrace of e.g. a FunctionClauseError carries the record as arguments.
    stacktrace = if include?, do: stacktrace, else: Errors.redact_stacktrace(stacktrace)

    reraise error, stacktrace
  end

  defp record_fields(record, _row, _headers, _keys) when is_list(record), do: record

  defp record_fields(record, _row, _headers, _keys) when is_tuple(record),
    do: Tuple.to_list(record)

  defp record_fields(record, row, headers, _keys) when is_map(record) and headers in [nil, []] do
    raise EncodeError, reason: :map_without_headers, row: row
  end

  defp record_fields(%module{} = struct, row, _headers, keys) do
    Enum.map(keys, fn {header, key} ->
      case fetch_key(struct, header, key) do
        {:ok, value} -> value
        :error -> raise EncodeError, reason: {:unknown_header, header, module}, row: row
      end
    end)
  end

  defp record_fields(map, row, headers, keys) when is_map(map) do
    {values, matched?} =
      Enum.map_reduce(keys, false, fn {header, key}, matched? ->
        case fetch_key(map, header, key) do
          {:ok, value} -> {value, true}
          # Plain maps may be sparse: a missing key is an empty field...
          :error -> {nil, matched?}
        end
      end)

    # ...but a row matching none of the headers is a header/key mismatch.
    if matched?,
      do: values,
      else: raise(EncodeError, reason: {:no_matching_headers, headers}, row: row)
  end

  defp record_fields(other, row, _headers, _keys) do
    raise EncodeError, reason: {:invalid_row, BeamExport.Ecto.type_name(other)}, row: row
  end

  # Resolved once per export: a string header can also address the existing atom
  # key with the same name (headers never create atoms).
  defp resolve_header_keys(headers) do
    Enum.map(headers, fn
      header when is_binary(header) ->
        key =
          try do
            String.to_existing_atom(header)
          rescue
            ArgumentError -> nil
          end

        {header, key}

      header ->
        {header, nil}
    end)
  end

  defp fetch_key(map, header, key) do
    case Map.fetch(map, header) do
      {:ok, value} -> {:ok, value}
      :error when is_atom(key) and not is_nil(key) -> Map.fetch(map, key)
      :error -> :error
    end
  end
end
