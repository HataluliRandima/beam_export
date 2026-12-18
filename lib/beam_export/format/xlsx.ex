if Code.ensure_loaded?(Exceed) do
  defmodule BeamExport.Format.XLSX do
    @moduledoc false
    # Excel workbooks with one worksheet, written as a stream by the `exceed`
    # library (https://hex.pm/packages/exceed). Text is stored as inline strings,
    # so memory does not grow with the export.
    #
    # Values are checked here before `exceed` sees them, because Excel rejects a
    # whole file over one bad cell:
    #
    #   * text must be valid UTF-8 without characters XML 1.0 forbids (control
    #     characters other than TAB, LF and CR) and at most 32_767 characters
    #   * DateTime values must be in UTC (Excel has no time zones)
    #   * Decimal values become Excel numbers (double precision)
    #   * Time values become ISO 8601 text
    #   * integers with more than 15 digits become text (Excel keeps 15 digits)
    #   * `_xHHHH_` sequences in text are escaped so Excel does not decode them
    #   * a worksheet holds at most 1_048_576 rows, header row included
    #
    # Text cells are never evaluated as formulas, so `:sanitize_formulas` does not
    # apply.

    @behaviour BeamExport.Format

    alias BeamExport.{EncodeError, LimitError}

    @max_data_rows 1_048_575
    @max_cell_chars 32_767
    @max_exact_integer 999_999_999_999_999
    @default_sheet_name "Sheet1"

    @impl true
    def content_type,
      do: {"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", nil}

    @impl true
    def encode(rows, headers, opts) do
      headers = Enum.with_index(headers, 1) |> Enum.map(fn {h, col} -> header(h, col) end)

      # Built on each enumeration, so a stream enumerated twice counts each run's
      # records from zero.
      fn acc, fun -> rows |> workbook(headers, opts) |> Enumerable.reduce(acc, fun) end
    end

    defp workbook(rows, headers, opts) do
      counter = :counters.new(1, [])

      cells =
        Stream.map(rows, fn {row, fields} ->
          if row > @max_data_rows do
            raise LimitError, limit: :xlsx_rows, value: @max_data_rows
          end

          cells = cells(fields, row)
          :counters.add(counter, 1, 1)
          cells
        end)

      worksheet =
        Exceed.Worksheet.new(
          Keyword.get(opts, :sheet_name) || @default_sheet_name,
          headers,
          cells
        )

      "BeamExport"
      |> Exceed.Workbook.new()
      |> Exceed.Workbook.add_worksheet(worksheet)
      |> Exceed.stream!()
      # Output and input are not aligned (the zip writer buffers), so each output
      # chunk reports the records consumed since the previous one.
      |> Stream.transform(0, fn iodata, reported ->
        consumed = :counters.get(counter, 1)
        {[{:chunk, consumed - reported, iodata}], consumed}
      end)
    end

    defp header(value, column) do
      case cell(value) do
        text when is_binary(text) -> text
        other -> to_string(other)
      end
    rescue
      e in EncodeError -> reraise %{e | row: nil, column: column}, __STACKTRACE__
    end

    defp cells(fields, row) do
      fields
      |> Enum.with_index(1)
      |> Enum.map(fn {value, column} -> cell(value, row, column) end)
    end

    defp cell(value, row, column) do
      cell(value)
    rescue
      e in EncodeError -> reraise %{e | row: row, column: column}, __STACKTRACE__
    end

    defp cell(nil), do: nil
    defp cell(value) when is_boolean(value), do: value
    # Excel keeps 15 significant digits, so longer integers (IDs, for example) are
    # written as text to keep every digit.
    defp cell(value) when is_integer(value) and abs(value) <= @max_exact_integer, do: value
    defp cell(value) when is_integer(value), do: Integer.to_string(value)
    defp cell(value) when is_float(value), do: value
    defp cell(value) when is_binary(value), do: text(value)
    defp cell(value) when is_atom(value), do: text(Atom.to_string(value))
    defp cell(%Date{} = value), do: value
    defp cell(%NaiveDateTime{} = value), do: value
    defp cell(%DateTime{time_zone: "Etc/UTC"} = value), do: value

    defp cell(%DateTime{time_zone: zone}) do
      raise EncodeError, reason: {:unsupported_value, "DateTime in time zone #{zone}"}
    end

    defp cell(%Time{} = value), do: Time.to_iso8601(value)

    if Code.ensure_loaded?(Decimal) do
      defp cell(%Decimal{coef: coef} = value) when is_integer(coef) do
        Decimal.to_float(value)
      rescue
        _ ->
          reraise EncodeError.exception(
                    reason: {:unsupported_value, "Decimal out of Excel's range"}
                  ),
                  __STACKTRACE__
      end

      defp cell(%Decimal{} = value) do
        raise EncodeError, reason: {:unsupported_value, "Decimal #{Decimal.to_string(value)}"}
      end
    end

    defp cell(%module{} = struct) do
      if String.Chars.impl_for(struct) do
        text(to_string(struct))
      else
        raise EncodeError, reason: {:unsupported_value, "struct #{inspect(module)}"}
      end
    end

    defp cell(other) do
      raise EncodeError, reason: {:unsupported_value, BeamExport.Ecto.type_name(other)}
    end

    defp text(value) do
      cond do
        not String.valid?(value) ->
          raise EncodeError, reason: {:invalid_text, "invalid UTF-8"}

        :binary.match(value, invalid_xml_pattern()) != :nomatch ->
          {start, _length} = :binary.match(value, invalid_xml_pattern())
          <<codepoint::utf8, _::binary>> = binary_part(value, start, byte_size(value) - start)
          hex = codepoint |> Integer.to_string(16) |> String.pad_leading(4, "0")
          raise EncodeError, reason: {:invalid_text, "the character U+#{hex}"}

        too_long?(value) ->
          raise EncodeError, reason: {:invalid_text, "more than #{@max_cell_chars} characters"}

        true ->
          escape_underscore_codes(value)
      end
    end

    # Excel reads `_xHHHH_` in cell text as an escaped character (`_x0041_` shows as
    # "A"; ECMA-376 ST_Xstring). The underscore of such a sequence is itself escaped
    # as `_x005F_`, as Excel does, so the text shows as written. Readers that do not
    # decode these sequences show the escaped form.
    defp escape_underscore_codes(value) do
      if :binary.match(value, "_x") == :nomatch do
        value
      else
        Regex.replace(~r/_(?=x[0-9A-Fa-f]{4}_)/, value, "_x005F_")
      end
    end

    # Excel counts UTF-16 code units. A string has at most as many UTF-16 units as
    # UTF-8 bytes, so the exact count is only needed for long strings.
    defp too_long?(value) when byte_size(value) <= @max_cell_chars, do: false

    defp too_long?(value),
      do: byte_size(:unicode.characters_to_binary(value, :utf8, :utf16)) > 2 * @max_cell_chars

    # Characters XML 1.0 forbids: C0 controls except TAB, LF, CR, plus U+FFFE and
    # U+FFFF. Compiled once and cached, as compiled patterns cannot be literals.
    defp invalid_xml_pattern do
      case :persistent_term.get({__MODULE__, :invalid_xml}, nil) do
        nil ->
          controls = for byte <- 0..31, byte not in [?\t, ?\n, ?\r], do: <<byte>>

          pattern =
            :binary.compile_pattern([<<0xEF, 0xBF, 0xBE>>, <<0xEF, 0xBF, 0xBF>> | controls])

          :persistent_term.put({__MODULE__, :invalid_xml}, pattern)
          pattern

        pattern ->
          pattern
      end
    end
  end
end
