defmodule BeamExport.Format do
  @moduledoc false
  # Output formats. A format turns a stream of `{row, fields}` (1-based data row
  # number and the record's field values, already extracted by `:columns`,
  # `:mapper` or `:headers`) into a stream of `{:chunk, record_count, iodata}`.
  #
  # Everything around encoding is shared by every format: reading the source, field
  # extraction, `:max_export_rows`, `:max_export_bytes`, telemetry and destinations.
  #
  # The behaviour is internal for now; it may become public once a third format
  # has proven its shape.

  @type headers :: [String.t() | atom()] | nil
  @type chunk :: {:chunk, non_neg_integer(), iodata()}

  @callback encode(rows :: Enumerable.t(), headers(), opts :: keyword()) :: Enumerable.t()

  @doc "Default HTTP content type and charset."
  @callback content_type() :: {String.t(), String.t() | nil}

  @formats [:csv, :ndjson, :xlsx]

  @doc "Every supported format name."
  def formats, do: @formats

  @doc "The module implementing `format`."
  def module(:csv), do: BeamExport.Format.CSV
  def module(:ndjson), do: BeamExport.Format.NDJSON
  def module(:xlsx), do: BeamExport.Format.XLSX

  @doc """
  The format for `opts` and an optional target path or download filename: the
  `:format` option when given, otherwise inferred from the extension (ignoring a
  trailing `.gz`), otherwise `:csv`.
  """
  @spec resolve(keyword(), Path.t() | nil) :: :csv | :ndjson | :xlsx
  def resolve(opts, path) do
    case Keyword.get(opts, :format) do
      nil -> from_path(path)
      format -> format
    end
  end

  defp from_path(nil), do: :csv

  defp from_path(path) do
    path
    |> to_string()
    |> Path.basename()
    |> String.downcase()
    |> String.replace_suffix(".gz", "")
    |> Path.extname()
    |> case do
      ".xlsx" -> :xlsx
      ext when ext in [".ndjson", ".jsonl"] -> :ndjson
      _ -> :csv
    end
  end

  @doc """
  Checks options that only make sense for some formats. Runs after defaults are
  applied, so CSV-only options are rejected only when set to a non-default value.
  """
  @spec validate!(atom(), keyword(), Path.t() | nil) :: :ok
  def validate!(format, opts, path) do
    unless format == :csv do
      reject_csv_only!(format, opts)
    end

    if format == :xlsx do
      validate_xlsx!(opts, path)
    else
      if Keyword.get(opts, :sheet_name) != nil do
        raise ArgumentError,
              ":sheet_name only applies to XLSX exports, but the format is #{inspect(format)}"
      end
    end

    if format == :ndjson do
      reject_duplicate_keys!(header_names(opts))
    end

    :ok
  end

  defp reject_csv_only!(format, opts) do
    checks = [
      {:separator, ","},
      {:line_terminator, "\r\n"},
      {:bom, false}
    ]

    for {key, default} <- checks, Keyword.get(opts, key, default) != default do
      raise ArgumentError,
            "#{inspect(key)} only applies to CSV exports, but the format is #{inspect(format)}"
    end

    :ok
  end

  @max_xlsx_columns 16_384

  defp validate_xlsx!(opts, path) do
    unless Code.ensure_loaded?(Exceed) do
      raise ArgumentError,
            "XLSX exports require the optional :exceed dependency. " <>
              ~s(Add {:exceed, "~> 0.7"} to your deps)
    end

    if gzip?(opts, path) do
      raise ArgumentError,
            "XLSX files are already compressed; remove `compress:` or the .gz extension"
    end

    case header_names(opts) do
      [] ->
        raise ArgumentError,
              "XLSX exports need column titles: pass :headers or :columns"

      names when length(names) > @max_xlsx_columns ->
        raise ArgumentError,
              "an Excel worksheet has at most #{@max_xlsx_columns} columns, " <>
                "got #{length(names)}"

      _names ->
        :ok
    end

    validate_sheet_name!(Keyword.get(opts, :sheet_name))
  end

  defp gzip?(opts, path) do
    case Keyword.get(opts, :compress) do
      nil -> path != nil and String.ends_with?(String.downcase(to_string(path)), ".gz")
      compress -> compress in [true, :gzip]
    end
  end

  # Excel's rules for worksheet names.
  defp validate_sheet_name!(nil), do: :ok

  defp validate_sheet_name!(name) when is_binary(name) do
    case sheet_name_problem(name) do
      nil -> :ok
      problem -> raise ArgumentError, ":sheet_name #{problem}, got #{inspect(name)}"
    end
  end

  defp validate_sheet_name!(name) do
    raise ArgumentError, ":sheet_name must be a string, got #{inspect(name)}"
  end

  defp sheet_name_problem(name) do
    cond do
      not String.valid?(name) ->
        "must be valid UTF-8"

      not sheet_name_length_ok?(name) ->
        "must be 1 to 31 characters"

      String.match?(name, ~r/[\x00-\x1F]/) ->
        "cannot contain control characters"

      String.downcase(name) == "history" ->
        ~s(cannot be "History", which Excel reserves)

      String.contains?(name, ["[", "]", ":", "*", "?", "/", "\\"]) ->
        "cannot contain any of [ ] : * ? / \\"

      apostrophe_edge?(name) ->
        "cannot start or end with an apostrophe"

      true ->
        nil
    end
  end

  # Excel counts UTF-16 code units.
  defp sheet_name_length_ok?(name),
    do: name != "" and byte_size(:unicode.characters_to_binary(name, :utf8, :utf16)) <= 62

  defp apostrophe_edge?(name), do: String.starts_with?(name, "'") or String.ends_with?(name, "'")

  defp reject_duplicate_keys!(names) do
    duplicates =
      names |> Enum.map(&to_string/1) |> Enum.frequencies() |> Enum.filter(&(elem(&1, 1) > 1))

    unless duplicates == [] do
      raise ArgumentError,
            "NDJSON object keys must be unique, but these headers repeat: " <>
              inspect(Enum.map(duplicates, &elem(&1, 0)))
    end

    :ok
  end

  @doc "Column titles from `:columns` or `:headers`, or `[]`."
  def header_names(opts) do
    case Keyword.get(opts, :columns) do
      [_ | _] = columns ->
        Enum.map(columns, fn
          {header, _accessor} -> header
          key -> key
        end)

      _ ->
        Keyword.get(opts, :headers) || []
    end
  end
end
