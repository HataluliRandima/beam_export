defmodule BeamExport.DataRowsTest do
  use ExUnit.Case, async: true

  defp tmp_path do
    path = Path.join(System.tmp_dir!(), "data_rows_#{System.unique_integer([:positive])}.csv")
    on_exit(fn -> File.rm(path) end)
    path
  end

  test "data_rows excludes the header row; rows still includes it" do
    rows = [[1], [2], [3]]

    assert {:ok, _, %{rows: 4, data_rows: 3}} = BeamExport.to_iodata(rows, headers: ["N"])
    assert {:ok, %{rows: 4, data_rows: 3}} = BeamExport.to_file(rows, tmp_path(), headers: ["N"])

    assert {:ok, %{rows: 4, data_rows: 3}} =
             BeamExport.to_file([%{n: 1}, %{n: 2}, %{n: 3}], tmp_path(), columns: [:n])
  end

  test "without headers both counts are equal" do
    assert {:ok, _, %{rows: 2, data_rows: 2}} = BeamExport.to_iodata([[1], [2]])
    assert {:ok, _, %{rows: 2, data_rows: 2}} = BeamExport.to_iodata([[1], [2]], headers: [])
  end

  test "an empty export with headers has zero data rows" do
    assert {:ok, _, %{rows: 1, data_rows: 0}} = BeamExport.to_iodata([], headers: ["N"])
  end

  test "the BOM is not a row" do
    assert {:ok, _, %{rows: 2, data_rows: 1}} =
             BeamExport.to_iodata([[1]], headers: ["N"], bom: true)
  end
end
