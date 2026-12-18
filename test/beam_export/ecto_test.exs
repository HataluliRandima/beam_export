defmodule BeamExport.EctoTest do
  use BeamExport.DataCase, async: false

  alias BeamExport.Test.CSV, as: TestParser

  setup do
    # 50 users; even ids are admins.
    insert_users(50)
    :ok
  end

  describe "Ecto streaming" do
    test "streams entire table with headers and mapper" do
      query = from(u in User, order_by: u.id)

      stream =
        BeamExport.to_stream({Repo, query},
          headers: ["ID", "Name", "Email", "Role"],
          mapper: fn u -> [u.id, u.name, u.email, u.role] end,
          max_rows: 10
        )

      result = stream |> Enum.to_list() |> IO.iodata_to_binary()
      parsed = TestParser.parse_string(result, skip_headers: false)

      # 1 header row + 50 user rows = 51 rows
      assert length(parsed) == 51
      assert hd(parsed) == ["ID", "Name", "Email", "Role"]
      # IDs are read back rather than assumed: PostgreSQL sequences are not reset
      # when a sandboxed test rolls back.
      [id1, id2 | _] = Repo.all(from(u in User, select: u.id, order_by: u.id))
      assert Enum.at(parsed, 1) == ["#{id1}", "User 1", "user1@example.com", "member"]
      assert Enum.at(parsed, 2) == ["#{id2}", "User 2", "user2@example.com", "admin"]
    end

    test ":columns reads Ecto schema structs" do
      query = from(u in User, where: u.role == "admin", order_by: u.id, limit: 2)

      assert {:ok, iodata, %{rows: 2}} =
               BeamExport.to_iodata({Repo, query},
                 columns: [
                   {"Name", :name},
                   {"Email Address", :email},
                   {"Admin?", &(&1.role == "admin")}
                 ],
                 max_rows: 1
               )

      assert IO.iodata_to_binary(iodata) ==
               "Name,Email Address,Admin?\r\n" <>
                 "User 2,user2@example.com,true\r\nUser 4,user4@example.com,true\r\n"
    end

    test "exports a query to XLSX and NDJSON" do
      query = from(u in User, where: u.role == "admin", order_by: u.id, limit: 3)
      columns = [{"Name", :name}, {"Email", :email}, {"Joined", :inserted_at}]
      path = Path.join(System.tmp_dir!(), "ecto_#{System.unique_integer([:positive])}.xlsx")
      on_exit(fn -> File.rm(path) end)

      assert {:ok, %{rows: 3}} =
               BeamExport.to_file({Repo, query}, path, columns: columns, max_rows: 2)

      {:ok, package} = XlsxReader.open(path)

      assert {:ok, [["Name", "Email", "Joined"], ["User 2", "user2@example.com", joined] | _]} =
               XlsxReader.sheet(package, "Sheet1")

      assert joined == ~N[2026-01-01 00:00:00]

      assert {:ok, ndjson, %{rows: 3}} =
               BeamExport.to_iodata({Repo, query}, format: :ndjson, columns: columns)

      assert ndjson
             |> IO.iodata_to_binary()
             |> String.split("\n", trim: true)
             |> hd()
             |> Jason.decode!() ==
               %{
                 "Name" => "User 2",
                 "Email" => "user2@example.com",
                 "Joined" => "2026-01-01T00:00:00"
               }
    end

    test "streams filtered query" do
      query = from(u in User, where: u.role == "admin", order_by: u.id)

      stream =
        BeamExport.to_stream({Repo, query},
          headers: ["Name", "Role"],
          mapper: fn u -> [u.name, u.role] end
        )

      result = stream |> Enum.to_list() |> IO.iodata_to_binary()
      parsed = TestParser.parse_string(result, skip_headers: false)

      # 1 header + 25 admins = 26 rows
      assert length(parsed) == 26
      assert Enum.all?(tl(parsed), fn [_name, role] -> role == "admin" end)
    end

    test "raises BeamExport.PreloadError when preloads are present" do
      query = from(u in User, preload: [:posts])

      assert_raise BeamExport.PreloadError, fn ->
        BeamExport.to_stream({Repo, query}) |> Enum.to_list()
      end
    end

    test "early stream halting closes worker and releases database cleanly" do
      query = from(u in User, order_by: u.id)

      # Take only first 2 chunks
      first_few =
        BeamExport.to_stream({Repo, query},
          headers: ["ID"],
          mapper: fn u -> [u.id] end,
          chunk_size: 5,
          max_rows: 5
        )
        |> Stream.take(3)
        |> Enum.to_list()
        |> IO.iodata_to_binary()

      parsed = TestParser.parse_string(first_few, skip_headers: false)
      # 1 header row + 2 chunks of 5 rows = 11 rows
      assert length(parsed) == 11
    end
  end
end
