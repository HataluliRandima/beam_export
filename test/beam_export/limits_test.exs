defmodule BeamExport.LimitsTest do
  use ExUnit.Case, async: true

  alias BeamExport.LimitError

  defp tmp_path(ext \\ ".csv") do
    path = Path.join(System.tmp_dir!(), "limits_#{System.unique_integer([:positive])}#{ext}")
    on_exit(fn -> File.rm(path) end)
    path
  end

  defp rows(n), do: for(i <- 1..n, do: [i])

  describe ":max_export_rows" do
    test "an export at the limit succeeds; the header is not counted" do
      assert {:ok, _, %{data_rows: 3}} =
               BeamExport.to_iodata(rows(3), headers: ["N"], max_export_rows: 3)
    end

    test "one record over the limit fails the export" do
      assert {:error, %LimitError{limit: :max_export_rows, value: 3} = error} =
               BeamExport.to_iodata(rows(4), max_export_rows: 3)

      assert Exception.message(error) =~ "more than 3 data rows"
    end

    test "reads at most one record past the limit" do
      parent = self()

      source =
        Stream.map(1..1_000_000, fn i ->
          send(parent, {:read, i})
          [i]
        end)

      assert {:error, %LimitError{}} = BeamExport.to_iodata(source, max_export_rows: 5)
      assert_received {:read, 6}
      refute_received {:read, 7}
    end

    test "to_file leaves no file behind and keeps an existing one" do
      path = tmp_path()
      assert {:error, %LimitError{}} = BeamExport.to_file(rows(10), path, max_export_rows: 2)
      refute File.exists?(path)

      File.write!(path, "previous")
      assert {:error, %LimitError{}} = BeamExport.to_file(rows(10), path, max_export_rows: 2)
      assert File.read!(path) == "previous"
    end

    test "to_stream raises while consumed" do
      stream = BeamExport.to_stream(rows(10), max_export_rows: 2)
      assert_raise LimitError, fn -> Enum.to_list(stream) end
    end

    test ":infinity and nil mean no limit" do
      assert {:ok, _, %{rows: 5}} = BeamExport.to_iodata(rows(5), max_export_rows: :infinity)
      assert {:ok, _, %{rows: 5}} = BeamExport.to_iodata(rows(5), max_export_rows: nil)
    end
  end

  describe ":max_export_bytes" do
    test "counts every byte of the output, including the header and BOM" do
      # "N\r\n" + 3 × "x\r\n" = 12 bytes; the BOM adds 3.
      data = [["x"], ["x"], ["x"]]

      assert {:ok, _, %{bytes: 12}} =
               BeamExport.to_iodata(data, headers: ["N"], max_export_bytes: 12)

      assert {:error, %LimitError{limit: :max_export_bytes, value: 12}} =
               BeamExport.to_iodata(data, headers: ["N"], max_export_bytes: 12, bom: true)
    end

    test "a stream consumer never receives bytes past the limit" do
      stream = BeamExport.to_stream(rows(100), chunk_size: 10, max_export_bytes: 50)
      {:ok, agent} = Agent.start_link(fn -> 0 end)

      assert_raise LimitError, fn ->
        Enum.each(stream, fn chunk ->
          Agent.update(agent, &(&1 + IO.iodata_length(chunk)))
        end)
      end

      assert Agent.get(agent, & &1) <= 50
    end

    test "limits the uncompressed size of gzip files" do
      path = tmp_path(".csv.gz")
      big = for _ <- 1..1_000, do: [String.duplicate("a", 100)]

      assert {:error, %LimitError{}} = BeamExport.to_file(big, path, max_export_bytes: 10_000)
      refute File.exists?(path)
    end
  end

  test "invalid limits raise ArgumentError" do
    for {key, value} <- [max_export_rows: 0, max_export_rows: -1, max_export_bytes: "10"] do
      assert_raise ArgumentError, ~r/#{key}/, fn -> BeamExport.to_iodata([], [{key, value}]) end
    end
  end

  test "staged downloads wrap the limit error in ExportError" do
    error =
      assert_raise BeamExport.ExportError, fn ->
        BeamExport.Plug.send_staged_export(Plug.Test.conn(:get, "/"), "x.csv", rows(10),
          max_export_rows: 2
        )
      end

    assert %LimitError{} = error.reason
  end
end
