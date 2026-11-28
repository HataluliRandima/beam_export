defmodule BeamExport.ColumnsTest do
  use ExUnit.Case, async: true

  alias BeamExport.{EncodeError, MappingError}

  defmodule Person do
    defstruct [:id, :name, :email]
  end

  defp export(source, opts) do
    case BeamExport.to_iodata(source, opts) do
      {:ok, iodata, _meta} -> {:ok, IO.iodata_to_binary(iodata)}
      {:error, error} -> {:error, error}
    end
  end

  defp people do
    [
      %Person{id: 1, name: "Alice", email: "alice@example.com"},
      %Person{id: 2, name: "Bob", email: "bob@example.com"}
    ]
  end

  describe "reading values" do
    test "titles, struct keys and functions" do
      assert {:ok, csv} =
               export(people(),
                 columns: [
                   {"ID", :id},
                   {"Email Address", :email},
                   {"Shout", &String.upcase(&1.name)}
                 ]
               )

      assert csv ==
               "ID,Email Address,Shout\r\n" <>
                 "1,alice@example.com,ALICE\r\n" <>
                 "2,bob@example.com,BOB\r\n"
    end

    test "a bare atom is both the header and the key" do
      assert {:ok, csv} = export(people(), columns: [:id, {"Name", :name}])
      assert csv == "id,Name\r\n1,Alice\r\n2,Bob\r\n"
    end

    test "string keys read maps with string keys" do
      rows = [%{"id" => 1, "city" => "Tōkyō"}]
      assert {:ok, csv} = export(rows, columns: [{"ID", "id"}, {"City", "city"}])
      assert csv == "ID,City\r\n1,Tōkyō\r\n"
    end

    test "a key missing from a plain map is an empty field" do
      rows = [%{id: 1, email: "a@x.io"}, %{id: 2}]
      assert {:ok, csv} = export(rows, columns: [:id, :email])
      assert csv == "id,email\r\n1,a@x.io\r\n2,\r\n"
    end

    test "functions work on any record, including lists and tuples" do
      assert {:ok, csv} =
               export([{1, "a"}, {2, "b"}],
                 columns: [{"N", &elem(&1, 0)}, {"L", &elem(&1, 1)}]
               )

      assert csv == "N,L\r\n1,a\r\n2,b\r\n"
    end

    test "headers are formula-sanitized like any other text" do
      assert {:ok, csv} = export([%{a: 1}], columns: [{"=cmd", :a}])
      assert csv == "'=cmd\r\n1\r\n"
    end

    test "works with to_stream, to_file and chunking" do
      rows = for i <- 1..7, do: %{id: i}

      streamed =
        rows
        |> BeamExport.to_stream(columns: [:id], chunk_size: 2)
        |> Enum.to_list()
        |> IO.iodata_to_binary()

      path = Path.join(System.tmp_dir!(), "columns_#{System.unique_integer([:positive])}.csv")
      on_exit(fn -> File.rm(path) end)

      assert {:ok, %{rows: 8}} = BeamExport.to_file(rows, path, columns: [:id], chunk_size: 2)
      assert File.read!(path) == streamed
      assert streamed == "id\r\n" <> Enum.map_join(1..7, &"#{&1}\r\n")
    end
  end

  describe "errors" do
    test "a key that is not a struct field raises instead of exporting a blank column" do
      assert {:error, %EncodeError{} = error} =
               export(people(), columns: [{"ID", :id}, {"Mail", :mail}])

      assert error.reason == {:unknown_column_key, :mail, Person}
      assert error.row == 1
      assert error.column == 2
      assert Exception.message(error) =~ ":mail"
    end

    test "string keys do not match atom-keyed structs" do
      assert {:error, %EncodeError{reason: {:unknown_column_key, "id", Person}}} =
               export(people(), columns: [{"ID", "id"}])
    end

    test "a map matching none of the keys raises" do
      assert {:error, %EncodeError{} = error} =
               export([%{"id" => 1}], columns: [:id, {"Upper", fn _ -> "x" end}])

      assert error.reason == {:no_matching_columns, [:id]}
      assert error.row == 1
    end

    test "keys on a record that is not a map raise" do
      assert {:error, %EncodeError{reason: {:not_a_map, "list"}, row: 1}} =
               export([[1, 2]], columns: [:id])
    end

    test "a raising function is a MappingError with the column, record redacted" do
      rows = [%{id: 1, secret: "s3cr3t"}, %{id: 2, secret: nil}]

      assert {:error, %MappingError{} = error} =
               export(rows, columns: [:id, {"Secret", &String.upcase(&1.secret)}])

      assert error.row == 2
      assert error.column == 2
      assert error.reason == {:exception, FunctionClauseError}
      assert error.record == :redacted
      message = Exception.message(error)
      assert message =~ ":columns function for column 2"
      refute message =~ "s3cr3t"
    end

    test "include_record_in_errors puts the record in the error" do
      assert {:error, %MappingError{record: %{id: 1}}} =
               export([%{id: 1}],
                 columns: [{"X", fn _ -> raise "boom" end}],
                 include_record_in_errors: true
               )
    end

    test "values without a CSV form still raise EncodeError with the column" do
      assert {:error, %EncodeError{reason: {:unsupported_value, "map"}, column: 2}} =
               export([%{id: 1, meta: %{a: 1}}], columns: [:id, :meta])
    end
  end

  describe "validation" do
    test "cannot be combined with :headers or :mapper" do
      for extra <- [[headers: ["ID"]], [mapper: &[&1.id]]] do
        assert_raise ArgumentError, ~r/:columns option cannot be combined/, fn ->
          BeamExport.to_iodata([], [columns: [:id]] ++ extra)
        end
      end
    end

    test "rejects malformed entries" do
      for columns <- [
            [],
            [nil],
            [true],
            ["id"],
            [{"ID", nil}],
            [{"ID", fn -> 1 end}],
            [{"ID", ""}],
            [{1, :id}],
            [{"ID", :id, :extra}],
            :id
          ] do
        assert_raise ArgumentError, fn -> BeamExport.to_iodata([], columns: columns) end
      end
    end

    test "columns: nil behaves as if it were not given" do
      assert {:ok, csv} = export([[1]], columns: nil, headers: ["N"])
      assert csv == "N\r\n1\r\n"
    end
  end
end
