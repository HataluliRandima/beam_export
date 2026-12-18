defmodule BeamExport.TelemetryTest do
  use ExUnit.Case, async: false

  # Telemetry handlers run in the process that emits the event, so only events
  # emitted by this test's own process are forwarded. Events from other tests
  # running concurrently are ignored.
  def handle_telemetry_event(event, measurements, metadata, %{test_pid: test_pid}) do
    if self() == test_pid do
      send(test_pid, {:telemetry_event, event, measurements, metadata})
    end
  end

  setup do
    test_pid = self()
    handler_id = "test-telemetry-handler-#{:rand.uniform(100_000)}"

    events = [
      [:beam_export, :export, :start],
      [:beam_export, :export, :chunk],
      [:beam_export, :export, :stop],
      [:beam_export, :export, :exception]
    ]

    :telemetry.attach_many(
      handler_id,
      events,
      &__MODULE__.handle_telemetry_event/4,
      %{test_pid: test_pid}
    )

    on_exit(fn ->
      :telemetry.detach(handler_id)
    end)

    :ok
  end

  describe "Telemetry instrumentation" do
    test "emits start, chunk, and stop events on successful export to file" do
      tmp_path = Path.join(System.tmp_dir!(), "telemetry_test_#{:rand.uniform(10_000)}.csv")

      data = [
        [1, "Alpha"],
        [2, "Beta"]
      ]

      assert {:ok, _} = BeamExport.to_file(data, tmp_path, headers: ["ID", "Name"])

      assert_receive {:telemetry_event, [:beam_export, :export, :start], %{system_time: _},
                      %{destination: :file, format: :csv}}

      assert_receive {:telemetry_event, [:beam_export, :export, :chunk], %{bytes: bytes},
                      %{destination: :file}}

      assert bytes > 0

      assert_receive {:telemetry_event, [:beam_export, :export, :stop],
                      %{duration: duration, rows: rows, bytes: total_bytes},
                      %{destination: :file, format: :csv}}

      assert duration > 0
      assert rows == 2
      assert total_bytes > 0

      File.rm(tmp_path)
    end

    test "emits start and stop events on to_iodata" do
      assert {:ok, _, _} = BeamExport.to_iodata([[1, "Val"]], headers: ["Num", "Str"])

      assert_receive {:telemetry_event, [:beam_export, :export, :start], _,
                      %{destination: :iodata}}

      assert_receive {:telemetry_event, [:beam_export, :export, :stop], %{rows: 1},
                      %{destination: :iodata}}
    end

    test "emits exception event on failure without leaking row data" do
      tmp_path = Path.join(System.tmp_dir!(), "telemetry_fail_#{:rand.uniform(10_000)}.csv")

      # Failure in mapper
      assert {:error, _} =
               BeamExport.to_file(
                 [%{secret_ssn: "123-45-6789"}],
                 tmp_path,
                 mapper: fn _item -> raise("mapper error") end
               )

      assert_receive {:telemetry_event, [:beam_export, :export, :exception], %{duration: _},
                      metadata}

      assert metadata.destination == :file
      assert metadata.kind == :error

      # Ensure metadata does not contain the sensitive row data
      metadata_binary = inspect(metadata)
      refute metadata_binary =~ "123-45-6789"
    end
  end

  # A Plug adapter whose client disconnects on the first chunk.
  defmodule DisconnectingAdapter do
    @moduledoc false
    def send_chunked(state, _status, _headers), do: {:ok, nil, state}
    def chunk(_state, _body), do: {:error, :closed}
    def get_http_protocol(_state), do: :"HTTP/1.1"
  end

  describe "to_stream/2 and send_chunked_export/4" do
    defp drain_events(acc \\ []) do
      receive do
        {:telemetry_event, [:beam_export, :export, name], measurements, metadata} ->
          drain_events([{name, measurements, metadata} | acc])
      after
        50 -> Enum.reverse(acc)
      end
    end

    test "a fully consumed stream emits start, one chunk per chunk, and stop" do
      rows = for i <- 1..5, do: [i]
      stream = BeamExport.to_stream(rows, headers: ["N"], chunk_size: 2)

      # Building the stream emits nothing; consuming it does.
      assert drain_events() == []
      output = stream |> Enum.to_list() |> IO.iodata_to_binary()

      events = drain_events()
      assert [{:start, %{system_time: _}, %{destination: :stream, format: :csv}} | rest] = events
      {chunks, [{:stop, stop, stop_meta}]} = Enum.split(rest, -1)

      assert Enum.map(chunks, fn {:chunk, %{rows: rows}, _} -> rows end) == [0, 2, 2, 1]
      assert Enum.all?(chunks, fn {:chunk, _, meta} -> meta == %{destination: :stream} end)
      assert stop.rows == 5
      assert stop.data_rows == 5
      assert stop.bytes == byte_size(output)
      assert stop.duration >= 0
      assert stop_meta == %{destination: :stream, format: :csv, halted: false}
    end

    test "a consumer that stops early produces stop with halted: true" do
      rows = for i <- 1..100, do: [i]
      assert [_first] = rows |> BeamExport.to_stream(chunk_size: 10) |> Enum.take(1)

      events = drain_events()
      assert {:stop, %{rows: 10}, %{halted: true}} = List.last(events)
      refute Enum.any?(events, &match?({:exception, _, _}, &1))
    end

    test "an error while consuming emits a redacted exception and no stop" do
      stream =
        BeamExport.to_stream([%{ssn: "123-45-6789"}, %{ssn: nil}],
          mapper: fn %{ssn: ssn} -> [String.upcase(ssn)] end,
          chunk_size: 1
        )

      assert_raise BeamExport.MappingError, fn -> Enum.to_list(stream) end

      events = drain_events()
      assert {:exception, %{duration: _}, metadata} = List.last(events)
      assert metadata.destination == :stream
      assert metadata.kind == :error
      assert %BeamExport.MappingError{record: :redacted, row: 2} = metadata.reason
      refute inspect(metadata) =~ "123-45-6789"
      refute Enum.any?(events, &match?({:stop, _, _}, &1))
    end

    test "a raw Erlang error is re-raised unchanged and normalized for telemetry" do
      source = Stream.map([1], fn _ -> :erlang.error(:boom) end)
      stream = BeamExport.to_stream(source)

      assert catch_error(Enum.to_list(stream)) == :boom

      assert {:exception, _, %{kind: :error, reason: %ErlangError{original: :boom}}} =
               List.last(drain_events())
    end

    test "a throw from the consumer is reported with its kind and re-thrown" do
      stream = BeamExport.to_stream([[1], [2]], chunk_size: 1)

      assert catch_throw(Enum.each(stream, fn _ -> throw(:stop_now) end)) == :stop_now

      assert {:exception, _, %{kind: :throw, reason: :stop_now}} = List.last(drain_events())
    end

    test "an exit from the mapper reaches the caller unchanged but is redacted in telemetry" do
      reason = {:timeout, {GenServer, :call, [Lookup, {:lookup, "jane@example.com"}, 5000]}}

      stream =
        BeamExport.to_stream([%{email: "jane@example.com"}], mapper: fn _ -> exit(reason) end)

      assert catch_exit(Enum.to_list(stream)) == reason

      assert {:exception, _, metadata} = List.last(drain_events())
      assert metadata.kind == :exit
      assert metadata.reason == {:timeout, :redacted}
      refute inspect(metadata) =~ "jane@example.com"
    end

    test "thrown values are reduced to an atom or an atom tag in telemetry" do
      for {thrown, expected} <- [
            {:stop, :stop},
            {{:found, "secret@example.com"}, {:found, :redacted}},
            {"secret@example.com", :redacted},
            {%{email: "secret@example.com"}, :redacted}
          ] do
        stream = BeamExport.to_stream([[1]], mapper: fn _ -> throw(thrown) end)

        assert catch_throw(Enum.to_list(stream)) == thrown
        assert {:exception, _, %{kind: :throw, reason: ^expected}} = List.last(drain_events())
      end
    end

    test "suspension (Stream.zip) keeps working and reports one stop" do
      stream = BeamExport.to_stream(for(i <- 1..6, do: [i]), chunk_size: 2)

      zipped = Stream.zip(stream, Stream.iterate(1, &(&1 + 1))) |> Enum.to_list()
      assert Enum.map(zipped, &elem(&1, 1)) == [1, 2, 3]

      events = drain_events()
      assert Enum.count(events, &match?({:start, _, _}, &1)) == 1

      assert [{:stop, %{rows: 6}, %{halted: false}}] =
               Enum.filter(events, &match?({:stop, _, _}, &1))
    end

    test "chunked downloads report destination :chunked" do
      conn =
        BeamExport.Plug.send_chunked_export(Plug.Test.conn(:get, "/"), "x.csv", [[1], [2]],
          headers: ["N"]
        )

      {_adapter, %{chunks: body}} = conn.adapter

      events = drain_events()
      assert {:start, _, %{destination: :chunked}} = hd(events)

      assert {:stop, %{rows: 2, bytes: bytes}, %{destination: :chunked, halted: false}} =
               List.last(events)

      assert bytes == byte_size(body)
    end

    test "a client disconnecting from a chunked download is reported as halted" do
      conn = %{Plug.Test.conn(:get, "/") | adapter: {DisconnectingAdapter, %{}}}
      rows = for i <- 1..50, do: [i]

      BeamExport.Plug.send_chunked_export(conn, "x.csv", rows, chunk_size: 10)

      assert {:stop, %{rows: 10}, %{destination: :chunked, halted: true}} =
               List.last(drain_events())
    end

    test "file and iodata exports report halted: false" do
      assert {:ok, _, _} = BeamExport.to_iodata([[1]])
      assert {:stop, _, %{destination: :iodata, halted: false}} = List.last(drain_events())
    end
  end
end
