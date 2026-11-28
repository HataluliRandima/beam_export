defmodule BeamExport.Format.NDJSONTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias BeamExport.EncodeError

  defp export(source, opts) do
    case BeamExport.to_iodata(source, Keyword.put_new(opts, :format, :ndjson)) do
      {:ok, iodata, meta} -> {:ok, IO.iodata_to_binary(iodata), meta}
      {:error, error} -> {:error, error}
    end
  end

  defp decode_lines(ndjson) do
    assert String.ends_with?(ndjson, "\n") or ndjson == ""
    ndjson |> String.split("\n", trim: true) |> Enum.map(&Jason.decode!/1)
  end

  defp tmp_path(name) do
    path = Path.join(System.tmp_dir!(), "#{System.unique_integer([:positive])}_#{name}")
    on_exit(fn -> File.rm(path) end)
    path
  end

  describe "shape" do
    test "with column titles each record is an object, keys in column order" do
      rows = [%{id: 1, name: "Alice"}, %{id: 2, name: "Bob"}]

      assert {:ok, ndjson, meta} = export(rows, columns: [{"ID", :id}, {"Name", :name}])
      assert ndjson == ~s({"ID":1,"Name":"Alice"}\n{"ID":2,"Name":"Bob"}\n)
      assert meta.rows == 2
      assert meta.bytes == byte_size(ndjson)
    end

    test "headers work too, and there is no header line" do
      assert {:ok, ndjson, %{rows: 1}} = export([[1, "a"]], headers: [:id, "name"])
      assert ndjson == ~s({"id":1,"name":"a"}\n)
    end

    test "without column titles each record is an array" do
      assert {:ok, ~s([1,"a"]\n[2,null]\n), _} = export([[1, "a"], {2, nil}], [])
    end

    test "an empty export is empty" do
      assert {:ok, "", %{rows: 0}} = export([], headers: ["a"])
    end

    test "a record with the wrong number of fields raises" do
      assert {:error, %EncodeError{} = error} =
               export([[1, 2], [3]], headers: ["a", "b"])

      assert error.reason == {:wrong_field_count, 2, 1}
      assert error.row == 2
    end
  end

  describe "values" do
    test "scalars, dates and decimals" do
      row = [
        nil,
        true,
        false,
        42,
        0.1,
        "text",
        :atom,
        ~D[2026-01-02],
        ~T[10:20:30],
        ~N[2026-01-02 10:20:30],
        ~U[2026-01-02 10:20:30Z],
        Decimal.new("1.10"),
        Decimal.new("1E+3"),
        URI.parse("https://example.com/x")
      ]

      assert {:ok, ndjson, _} = export([row], [])

      assert decode_lines(ndjson) == [
               [
                 nil,
                 true,
                 false,
                 42,
                 0.1,
                 "text",
                 "atom",
                 "2026-01-02",
                 "10:20:30",
                 "2026-01-02T10:20:30",
                 "2026-01-02T10:20:30Z",
                 "1.10",
                 "1000",
                 "https://example.com/x"
               ]
             ]
    end

    test "lists and maps are nested JSON" do
      row = [[1, [2, "x"]], %{"a" => %{b: [true, nil]}}, [], %{}]
      assert {:ok, ndjson, _} = export([row], [])
      assert decode_lines(ndjson) == [[[1, [2, "x"]], %{"a" => %{"b" => [true, nil]}}, [], %{}]]
    end

    test "strings are escaped; non-ASCII text is kept as is" do
      text = "quote \" backslash \\ newline \n tab \t nul \0 bell \a 東京 🎉"
      assert {:ok, ndjson, _} = export([[text]], [])
      assert [[^text]] = decode_lines(ndjson)
      assert ndjson =~ "東京 🎉"
      refute ndjson =~ "\n tab"
    end

    test "text is never formula-sanitized" do
      assert {:ok, ~s(["=1+1","-5"]\n), _} = export([["=1+1", "-5"]], [])
    end

    test "invalid UTF-8 raises with its position" do
      assert {:error, %EncodeError{} = error} = export([["ok", <<0xFF>>]], [])
      assert error.reason == {:invalid_text, "invalid UTF-8"}
      assert {error.row, error.column} == {1, 2}
    end

    test "values without a JSON form raise with their position" do
      for {value, type} <- [
            {{1, 2}, "tuple"},
            {self(), "pid"},
            {%{{1} => 1}, "map with tuple keys"},
            {%{nil => 1}, "map with nil keys"}
          ] do
        assert {:error, %EncodeError{} = error} = export([[1, value]], [])
        assert error.reason == {:unsupported_value, type}
        assert {error.row, error.column} == {1, 2}
      end
    end

    property "any JSON-like value round-trips through a JSON parser" do
      leaf =
        one_of([
          constant(nil),
          boolean(),
          integer(),
          float(),
          string(:printable),
          string(:utf8)
        ])

      json = tree(leaf, fn child -> one_of([list_of(child), map_of(string(:utf8), child)]) end)

      check all(values <- list_of(json, max_length: 5)) do
        assert {:ok, ndjson, _} = export([values], [])
        assert decode_lines(ndjson) == [values]
      end
    end
  end

  describe "options and destinations" do
    test "the format is inferred from .ndjson, .jsonl and their .gz forms" do
      for name <- ["x.ndjson", "x.JSONL", "x.ndjson.gz"] do
        path = tmp_path(name)
        assert {:ok, meta} = BeamExport.to_file([[1]], path, headers: ["n"])
        content = if meta.compressed, do: :zlib.gunzip(File.read!(path)), else: File.read!(path)
        assert content == ~s({"n":1}\n)
      end
    end

    test "CSV-only options are rejected; their defaults are accepted" do
      for opt <- [separator: ";", line_terminator: "\n", bom: true] do
        assert_raise ArgumentError, ~r/only applies to CSV/, fn ->
          BeamExport.to_iodata([], [{:format, :ndjson}, opt])
        end
      end

      assert {:ok, _, _} =
               BeamExport.to_iodata([[1]],
                 format: :ndjson,
                 separator: ",",
                 bom: false,
                 sanitize_formulas: true
               )
    end

    test "duplicate column titles are rejected" do
      assert_raise ArgumentError, ~r/must be unique/, fn ->
        BeamExport.to_iodata([], format: :ndjson, headers: ["a", :a])
      end
    end

    test "limits, streams and telemetry work as for CSV" do
      assert {:error, %BeamExport.LimitError{}} = export([[1], [2]], max_export_rows: 1)

      chunks = BeamExport.to_stream([[1], [2], [3]], format: :ndjson, chunk_size: 2)
      assert chunks |> Enum.to_list() |> IO.iodata_to_binary() == "[1]\n[2]\n[3]\n"
    end

    test "chunked and staged downloads use application/x-ndjson" do
      conn = Plug.Test.conn(:get, "/")

      staged = BeamExport.Plug.send_staged_export(conn, "events.ndjson", [[1]], headers: ["n"])
      assert Plug.Conn.get_resp_header(staged, "content-type") == ["application/x-ndjson"]
      assert staged.resp_body == ~s({"n":1}\n)

      chunked = BeamExport.Plug.send_chunked_export(conn, "events.jsonl", [[1]], [])
      assert Plug.Conn.get_resp_header(chunked, "content-type") == ["application/x-ndjson"]
    end
  end
end
