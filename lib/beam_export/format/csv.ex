defmodule BeamExport.Format.CSV do
  @moduledoc false
  # RFC 4180 CSV. See BeamExport.CSV.Encoder and BeamExport.CSV.Formatter.

  @behaviour BeamExport.Format

  alias BeamExport.CSV.Encoder
  alias BeamExport.EncodeError

  # UTF-8 byte order mark. Excel needs it to read a CSV file as UTF-8.
  @utf8_bom <<0xEF, 0xBB, 0xBF>>
  @default_chunk_size 500

  @impl true
  def content_type, do: {"text/csv", "utf-8"}

  @impl true
  def encode(rows, headers, opts) do
    ctx = Encoder.context(opts)
    chunk_size = Keyword.get(opts, :chunk_size, @default_chunk_size)

    data =
      rows
      |> Stream.map(fn {row, fields} -> encode_record(fields, row, ctx) end)
      |> Stream.chunk_every(chunk_size)
      |> Stream.map(fn encoded -> {:chunk, length(encoded), encoded} end)

    # The header row and the BOM are not records: they count as 0 rows.
    prefix =
      case headers do
        headers when headers in [nil, []] -> []
        headers -> [{:chunk, 0, Encoder.encode_fields(headers, ctx)}]
      end

    prefix =
      if Keyword.get(opts, :bom, false), do: [{:chunk, 0, @utf8_bom} | prefix], else: prefix

    case prefix do
      [] -> data
      prefix -> Stream.concat(prefix, data)
    end
  end

  defp encode_record(fields, row, ctx) do
    Encoder.encode_fields(fields, ctx)
  rescue
    e in EncodeError -> reraise %{e | row: row}, __STACKTRACE__
  end
end
