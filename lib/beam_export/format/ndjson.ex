defmodule BeamExport.Format.NDJSON do
  @moduledoc false
  # Newline-delimited JSON (https://github.com/ndjson/ndjson-spec): one JSON value
  # per line, separated by "\n". With column titles (`:headers` or `:columns`)
  # each record is an object keyed by the titles, in column order; without them,
  # an array. There is no header line. Values follow BeamExport.JSON.

  @behaviour BeamExport.Format

  alias BeamExport.{EncodeError, JSON}

  @default_chunk_size 500

  @impl true
  def content_type, do: {"application/x-ndjson", nil}

  @impl true
  def encode(rows, headers, opts) do
    chunk_size = Keyword.get(opts, :chunk_size, @default_chunk_size)
    keys = encoded_keys(headers)

    rows
    |> Stream.map(fn {row, fields} -> encode_record(fields, row, keys) end)
    |> Stream.chunk_every(chunk_size)
    |> Stream.map(fn lines -> {:chunk, length(lines), lines} end)
  end

  # Keys are encoded once per export: `"name":` for each column.
  defp encoded_keys(headers) when headers in [nil, []], do: nil

  defp encoded_keys(headers) do
    Enum.map(headers, &[JSON.string(to_string(&1)), ?:])
  end

  defp encode_record(fields, row, nil), do: [encode_fields(fields, row, &array/1), ?\n]

  defp encode_record(fields, row, keys) do
    expected = length(keys)
    actual = length(fields)

    if actual != expected do
      raise EncodeError, reason: {:wrong_field_count, expected, actual}, row: row
    end

    [encode_fields(fields, row, &object(&1, keys)), ?\n]
  end

  defp encode_fields(fields, row, wrap) do
    fields
    |> Enum.with_index(1)
    |> Enum.map(fn {value, column} -> encode_value(value, row, column) end)
    |> wrap.()
  end

  defp encode_value(value, row, column) do
    JSON.encode(value)
  rescue
    e in EncodeError -> reraise %{e | row: row, column: e.column || column}, __STACKTRACE__
  end

  defp array([]), do: "[]"
  defp array([first | rest]), do: [?[, first, Enum.map(rest, &[?,, &1]), ?]]

  defp object([], []), do: "{}"

  defp object([value | values], [key | keys]) do
    [?{, key, value, Enum.zip_with(values, keys, fn value, key -> [?,, key, value] end), ?}]
  end
end
