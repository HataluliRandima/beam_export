defmodule BeamExport.BomTest do
  use ExUnit.Case, async: true

  @bom <<0xEF, 0xBB, 0xBF>>

  defp tmp_path(ext \\ ".csv") do
    path = Path.join(System.tmp_dir!(), "bom_#{System.unique_integer([:positive])}#{ext}")
    on_exit(fn -> File.rm(path) end)
    path
  end

  test "is off by default" do
    assert {:ok, iodata, _} = BeamExport.to_iodata([["José"]], headers: ["Name"])
    assert IO.iodata_to_binary(iodata) == "Name\r\nJosé\r\n"
  end

  test "to_iodata prefixes the output once and counts it in bytes, not rows" do
    assert {:ok, iodata, meta} =
             BeamExport.to_iodata([["José"], ["東京"]], headers: ["Name"], bom: true)

    binary = IO.iodata_to_binary(iodata)
    assert binary == @bom <> "Name\r\nJosé\r\n東京\r\n"
    assert meta.rows == 3
    assert meta.bytes == byte_size(binary)
  end

  test "to_stream emits the BOM first and only once across chunks" do
    rows = for i <- 1..10, do: ["row #{i}"]

    binary =
      rows
      |> BeamExport.to_stream(bom: true, chunk_size: 3)
      |> Enum.to_list()
      |> IO.iodata_to_binary()

    assert <<@bom, rest::binary>> = binary
    refute rest =~ @bom
    assert rest |> String.split("\r\n", trim: true) |> length() == 10
  end

  test "is emitted for an empty export without headers" do
    assert {:ok, iodata, %{rows: 0, bytes: 3}} = BeamExport.to_iodata([], bom: true)
    assert IO.iodata_to_binary(iodata) == @bom
  end

  test "to_file writes it and reports the file size" do
    path = tmp_path()

    assert {:ok, meta} = BeamExport.to_file([["a"]], path, headers: ["h"], bom: true)
    assert File.read!(path) == @bom <> "h\r\na\r\n"
    assert meta.rows == 2
    assert meta.bytes == File.stat!(path).size
  end

  test "to_file puts it inside the gzip stream" do
    path = tmp_path(".csv.gz")

    assert {:ok, %{compressed: true}} = BeamExport.to_file([["a"]], path, bom: true)
    assert path |> File.read!() |> :zlib.gunzip() == @bom <> "a\r\n"
  end

  @tag :capture_log
  test "the chunk telemetry event for the BOM carries zero rows" do
    ref = make_ref()
    parent = self()

    :telemetry.attach(
      "bom-test-#{inspect(ref)}",
      [:beam_export, :export, :chunk],
      # Handlers are global; only count events from this test's export.
      fn _event, measurements, _meta, _ ->
        if self() == parent, do: send(parent, {ref, measurements})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach("bom-test-#{inspect(ref)}") end)

    assert {:ok, _} = BeamExport.to_file([["a"]], tmp_path(), bom: true)
    assert_receive {^ref, %{rows: 0, bytes: 3}}
    assert_receive {^ref, %{rows: 1, bytes: 3}}
  end

  test "rejects non-boolean values" do
    assert_raise ArgumentError, ~r/invalid value for BeamExport option :bom/, fn ->
      BeamExport.to_iodata([], bom: "yes")
    end
  end
end
