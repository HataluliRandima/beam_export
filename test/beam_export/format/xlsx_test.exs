defmodule BeamExport.Format.XLSXTest do
  use ExUnit.Case, async: true

  alias BeamExport.{EncodeError, LimitError}

  defp tmp_path(name \\ "export.xlsx") do
    path = Path.join(System.tmp_dir!(), "#{System.unique_integer([:positive])}_#{name}")
    on_exit(fn -> File.rm(path) end)
    path
  end

  defp read_sheet(path, sheet \\ "Sheet1") do
    {:ok, package} = XlsxReader.open(path)
    {:ok, rows} = XlsxReader.sheet(package, sheet)
    rows
  end

  defp read_binary(binary) do
    {:ok, package} = XlsxReader.open(binary, source: :binary)
    {:ok, rows} = XlsxReader.sheet(package, "Sheet1")
    rows
  end

  describe "writing" do
    test "values round-trip through an XLSX reader" do
      path = tmp_path()

      row = [
        nil,
        true,
        42,
        0.1,
        "Zoë 東京",
        :atom,
        ~D[2026-01-02],
        ~N[2026-01-02 10:20:30],
        ~U[2026-01-02 10:20:30Z],
        Decimal.new("12.50"),
        ~T[10:20:30],
        URI.parse("https://example.com")
      ]

      headers = for i <- 1..length(row), do: "c#{i}"

      assert {:ok, meta} = BeamExport.to_file([row], path, headers: headers)
      assert meta.rows == 1
      assert meta.bytes == File.stat!(path).size
      refute meta.compressed

      assert read_sheet(path) == [
               headers,
               [
                 "",
                 true,
                 42.0,
                 0.1,
                 "Zoë 東京",
                 "atom",
                 ~D[2026-01-02],
                 ~N[2026-01-02 10:20:30],
                 ~N[2026-01-02 10:20:30],
                 12.5,
                 "10:20:30",
                 "https://example.com"
               ]
             ]
    end

    test ":columns titles become the header row" do
      path = tmp_path()
      rows = [%{id: 1, email: "a@x.io"}, %{id: 2, email: "b@x.io"}]

      assert {:ok, %{rows: 2}} =
               BeamExport.to_file(rows, path, columns: [{"ID", :id}, {"Email", :email}])

      assert read_sheet(path) == [["ID", "Email"], [1.0, "a@x.io"], [2.0, "b@x.io"]]
    end

    test "text that looks like a formula is stored as text, unchanged" do
      path = tmp_path()
      assert {:ok, _} = BeamExport.to_file([["=1+1", "-5", "@x"]], path, headers: ~w(a b c))
      assert read_sheet(path) == [~w(a b c), ["=1+1", "-5", "@x"]]

      {xml, 0} = System.cmd("unzip", ["-p", path, "xl/worksheets/sheet1.xml"])
      refute xml =~ "<f>"
    end

    test ":sheet_name names the worksheet" do
      path = tmp_path()
      assert {:ok, _} = BeamExport.to_file([[1]], path, headers: ["n"], sheet_name: "Users")
      assert read_sheet(path, "Users") == [["n"], [1.0]]
    end

    test "an empty export has just the header row" do
      path = tmp_path()
      assert {:ok, %{rows: 0}} = BeamExport.to_file([], path, headers: ["a", "b"])
      assert read_sheet(path) == [["a", "b"]]
    end

    test "to_iodata and to_stream produce the same workbook" do
      rows = for i <- 1..1_000, do: [i, "row #{i}"]

      assert {:ok, iodata, %{rows: 1_000}} =
               BeamExport.to_iodata(rows, format: :xlsx, headers: ["n", "s"])

      streamed =
        rows
        |> BeamExport.to_stream(format: :xlsx, headers: ["n", "s"])
        |> Enum.to_list()
        |> IO.iodata_to_binary()

      assert read_binary(IO.iodata_to_binary(iodata)) == read_binary(streamed)
      assert length(read_binary(streamed)) == 1_001
    end

    @tag :capture_log
    test "telemetry chunks add up to the record count" do
      parent = self()
      ref = make_ref()

      :telemetry.attach_many(
        "xlsx-#{inspect(ref)}",
        [[:beam_export, :export, :chunk], [:beam_export, :export, :stop]],
        fn event, measurements, metadata, _ ->
          if self() == parent, do: send(parent, {ref, event, measurements, metadata})
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach("xlsx-#{inspect(ref)}") end)

      rows = for i <- 1..5_000, do: [i, String.duplicate("x", 50)]
      assert {:ok, _} = BeamExport.to_file(rows, tmp_path(), headers: ["n", "s"])

      chunk_rows = collect_chunk_rows(ref, 0)

      assert_received {^ref, [:beam_export, :export, :stop], %{rows: 5_000},
                       %{format: :xlsx, destination: :file}}

      assert chunk_rows == 5_000
    end
  end

  defp collect_chunk_rows(ref, total) do
    receive do
      {^ref, [:beam_export, :export, :chunk], %{rows: rows}, _} ->
        collect_chunk_rows(ref, total + rows)
    after
      0 -> total
    end
  end

  describe "format selection and options" do
    test "the format is inferred from .xlsx paths and download filenames" do
      path = tmp_path("Report.XLSX")
      assert {:ok, _} = BeamExport.to_file([[1]], path, headers: ["n"])
      assert read_sheet(path) == [["n"], [1.0]]

      conn =
        BeamExport.Plug.send_staged_export(Plug.Test.conn(:get, "/"), "r.xlsx", [[1]],
          headers: ["n"]
        )

      assert Plug.Conn.get_resp_header(conn, "content-type") == [
               "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
             ]

      assert read_binary(conn.resp_body) == [["n"], [1.0]]
    end

    test "format: :csv overrides the extension" do
      path = tmp_path()
      assert {:ok, _} = BeamExport.to_file([[1]], path, format: :csv)
      assert File.read!(path) == "1\r\n"
    end

    test "column titles are required" do
      assert_raise ArgumentError, ~r/need column titles/, fn ->
        BeamExport.to_iodata([[1]], format: :xlsx)
      end
    end

    test "gzip is rejected, explicitly or by extension" do
      assert_raise ArgumentError, ~r/already compressed/, fn ->
        BeamExport.to_file([[1]], tmp_path("x.xlsx.gz"), headers: ["n"])
      end

      assert_raise ArgumentError, ~r/already compressed/, fn ->
        BeamExport.to_file([[1]], tmp_path(), headers: ["n"], compress: true)
      end
    end

    test "CSV-only options are rejected" do
      for opt <- [separator: ";", line_terminator: "\n", bom: true] do
        assert_raise ArgumentError, ~r/only applies to CSV/, fn ->
          BeamExport.to_iodata([], [format: :xlsx, headers: ["n"]] ++ [opt])
        end
      end
    end

    test ":sheet_name is validated and only allowed for XLSX" do
      for name <- [
            "",
            String.duplicate("a", 32),
            # 16 graphemes, but 32 UTF-16 code units
            String.duplicate("😀", 16),
            <<0xFF>>,
            "tab\there",
            "History",
            "history",
            "a/b",
            "x?",
            "'quoted'"
          ] do
        assert_raise ArgumentError, ~r/:sheet_name/, fn ->
          BeamExport.to_iodata([], format: :xlsx, headers: ["n"], sheet_name: name)
        end
      end

      assert_raise ArgumentError, ~r/only applies to XLSX/, fn ->
        BeamExport.to_iodata([], sheet_name: "Data")
      end

      assert {:ok, _, _} =
               BeamExport.to_iodata([[1]],
                 format: :xlsx,
                 headers: ["n"],
                 sheet_name: String.duplicate("😀", 15) <> "a"
               )
    end
  end

  describe "values Excel would change" do
    # Excel decodes `_xHHHH_` in cell text (ECMA-376 ST_Xstring), so a literal one is
    # written with its underscore escaped as `_x005F_`, as Excel itself does. The
    # XLSX readers available to tests do not decode inline text, so the written XML
    # is checked instead.
    test "_xHHHH_ sequences in text are escaped so Excel shows them as written" do
      path = tmp_path()
      texts = ["_x0041_", "a_x00e9_b", "_x0041", "_xZZZZ_", "__x0041__", "plain"]

      assert {:ok, _} =
               BeamExport.to_file([texts], path, headers: ["_x0042_", "b", "c", "d", "e", "f"])

      {xml, 0} = System.cmd("unzip", ["-p", path, "xl/worksheets/sheet1.xml"])
      cells = Regex.scan(~r{<t>([^<]*)</t>}, xml, capture: :all_but_first) |> List.flatten()

      assert cells == [
               "_x005F_x0042_",
               "b",
               "c",
               "d",
               "e",
               "f",
               "_x005F_x0041_",
               "a_x005F_x00e9_b",
               "_x0041",
               "_xZZZZ_",
               "__x005F_x0041__",
               "plain"
             ]
    end

    test "integers beyond 15 digits are written as text, keeping every digit" do
      path = tmp_path()

      row = [
        999_999_999_999_999,
        1_000_000_000_000_000,
        1_234_567_890_123_456_789,
        -1_234_567_890_123_456_789
      ]

      assert {:ok, _} = BeamExport.to_file([row], path, headers: ~w(a b c d))

      assert read_sheet(path) == [
               ~w(a b c d),
               [
                 999_999_999_999_999.0,
                 "1000000000000000",
                 "1234567890123456789",
                 "-1234567890123456789"
               ]
             ]
    end
  end

  describe "enumerating twice" do
    test "each enumeration of an XLSX stream counts its own records" do
      parent = self()
      ref = make_ref()

      :telemetry.attach(
        "xlsx-twice-#{inspect(ref)}",
        [:beam_export, :export, :stop],
        fn _event, measurements, _metadata, _ ->
          if self() == parent, do: send(parent, {ref, measurements.rows})
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach("xlsx-twice-#{inspect(ref)}") end)

      stream = BeamExport.to_stream(for(i <- 1..10, do: [i]), format: :xlsx, headers: ["n"])
      first = stream |> Enum.to_list() |> IO.iodata_to_binary()
      second = stream |> Enum.to_list() |> IO.iodata_to_binary()

      assert_received {^ref, 10}
      assert_received {^ref, 10}
      assert read_binary(first) == read_binary(second)
    end
  end

  describe "values Excel cannot store" do
    test "control characters and invalid UTF-8 raise with their position" do
      for {text, description} <- [
            {"bell \a", "the character U+0007"},
            {"nul \0", "the character U+0000"},
            {<<0xFF>>, "invalid UTF-8"},
            {"￾", "the character U+FFFE"}
          ] do
        assert {:error, %EncodeError{} = error} =
                 BeamExport.to_iodata([["ok"], ["ok", text]], format: :xlsx, headers: ["a", "b"])

        assert error.reason == {:invalid_text, description}
        assert {error.row, error.column} == {2, 2}
      end
    end

    test "TAB, LF and CR are allowed" do
      path = tmp_path()
      assert {:ok, _} = BeamExport.to_file([["a\tb\nc\rd"]], path, headers: ["t"])
      assert [_, [text]] = read_sheet(path)
      assert text =~ "a\tb\nc"
    end

    test "a header with a control character raises for the header row" do
      assert {:error, %EncodeError{row: nil, column: 1}} =
               BeamExport.to_iodata([], format: :xlsx, headers: ["bad\a"])
    end

    test "cells hold at most 32,767 characters (UTF-16 code units)" do
      assert {:ok, _, _} =
               BeamExport.to_iodata([[String.duplicate("é", 32_767)]],
                 format: :xlsx,
                 headers: ["t"]
               )

      assert {:error, %EncodeError{reason: {:invalid_text, "more than 32767 characters"}}} =
               BeamExport.to_iodata([[String.duplicate("a", 32_768)]],
                 format: :xlsx,
                 headers: ["t"]
               )

      # An emoji is two UTF-16 code units.
      assert {:error, %EncodeError{}} =
               BeamExport.to_iodata([[String.duplicate("🎉", 16_384)]],
                 format: :xlsx,
                 headers: ["t"]
               )
    end

    test "a DateTime outside UTC raises" do
      dt = DateTime.from_naive!(~N[2026-01-01 10:00:00], "Etc/UTC")
      not_utc = %{dt | time_zone: "Europe/Paris", zone_abbr: "CET", utc_offset: 3600}

      assert {:error, %EncodeError{} = error} =
               BeamExport.to_iodata([[not_utc]], format: :xlsx, headers: ["t"])

      assert error.reason == {:unsupported_value, "DateTime in time zone Europe/Paris"}
      assert Exception.message(error) =~ "Excel has no time zones"
    end

    test "Decimal NaN and values out of Excel's range raise" do
      for value <- [Decimal.new("NaN"), Decimal.new("1E+400")] do
        assert {:error, %EncodeError{reason: {:unsupported_value, _}}} =
                 BeamExport.to_iodata([[value]], format: :xlsx, headers: ["d"])
      end
    end

    test "lists, maps and tuples raise, as in CSV" do
      for value <- [[1], %{a: 1}, {1}] do
        assert {:error, %EncodeError{reason: {:unsupported_value, _}, row: 1, column: 1}} =
                 BeamExport.to_iodata([[value]], format: :xlsx, headers: ["v"])
      end
    end
  end

  describe "failures" do
    test "a failed export leaves no file behind" do
      path = tmp_path()

      assert {:error, %EncodeError{}} =
               BeamExport.to_file([[1], [{:bad}]], path, headers: ["v"])

      refute File.exists?(path)
    end

    test ":max_export_rows applies" do
      assert {:error, %LimitError{limit: :max_export_rows}} =
               BeamExport.to_iodata([[1], [2]], format: :xlsx, headers: ["n"], max_export_rows: 1)
    end

    @tag timeout: 300_000
    @tag :slow
    test "more rows than a worksheet holds fails with LimitError" do
      rows = Stream.repeatedly(fn -> [1] end) |> Stream.take(1_048_576)

      assert {:error, %LimitError{limit: :xlsx_rows, value: 1_048_575} = error} =
               BeamExport.to_iodata(rows, format: :xlsx, headers: ["n"])

      assert Exception.message(error) =~ "Excel worksheet"
    end
  end
end
