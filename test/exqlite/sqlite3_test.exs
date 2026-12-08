defmodule Exqlite.Sqlite3Test do
  use ExUnit.Case

  alias Exqlite.Sqlite3
  alias Exqlite.Sqlite3NIF

  doctest Exqlite.Sqlite3

  describe ".open/1" do
    test "opens a database in memory" do
      {:ok, conn} = Sqlite3.open(":memory:")

      assert conn
    end

    test "opens a database on disk" do
      {:ok, path} = Temp.path()
      {:ok, conn} = Sqlite3.open(path)

      assert conn

      File.rm(path)
    end

    test "creates database path on disk when non-existent" do
      {:ok, path} = Temp.mkdir()
      {:ok, conn} = Sqlite3.open(path <> "/non_exist.db")

      assert conn

      File.rm(path)
    end

    test "opens a database in readonly mode" do
      # Create database with readwrite connection
      {:ok, path} = Temp.path()
      {:ok, rw_conn} = Sqlite3.open(path)

      create_table_query = "create table test (id integer primary key, stuff text)"
      :ok = Sqlite3.execute(rw_conn, create_table_query)

      insert_value_query = "insert into test (stuff) values ('This is a test')"
      :ok = Sqlite3.execute(rw_conn, insert_value_query)

      # Read from database with a readonly connection
      {:ok, ro_conn} = Sqlite3.open(path, mode: :readonly)

      select_query = "select id, stuff from test order by id asc"
      {:ok, statement} = Sqlite3.prepare(ro_conn, select_query)
      {:row, columns} = Sqlite3.step(ro_conn, statement)

      assert [1, "This is a test"] == columns

      # Readonly connection cannot insert
      assert {:error, "attempt to write a readonly database"} ==
               Sqlite3.execute(ro_conn, insert_value_query)
    end

    test "opens a database in a list of mode" do
      # Create database with readwrite connection
      {:ok, path} = Temp.path()
      {:ok, rw_conn} = Sqlite3.open(path)

      create_table_query = "create table test (id integer primary key, stuff text)"
      :ok = Sqlite3.execute(rw_conn, create_table_query)

      insert_value_query = "insert into test (stuff) values ('This is a test')"
      :ok = Sqlite3.execute(rw_conn, insert_value_query)

      # Read from database with a readonly connection
      {:ok, ro_conn} = Sqlite3.open(path, mode: [:readonly, :nomutex])

      select_query = "select id, stuff from test order by id asc"
      {:ok, statement} = Sqlite3.prepare(ro_conn, select_query)
      {:row, columns} = Sqlite3.step(ro_conn, statement)

      assert [1, "This is a test"] == columns
    end

    test "opens a database with invalid mode" do
      {:ok, path} = Temp.path()

      msg =
        "expected mode to be `:readwrite`, `:readonly` or list of modes, but received :notarealmode"

      assert_raise ArgumentError, msg, fn ->
        Sqlite3.open(path, mode: :notarealmode)
      end
    end

    test "opens a database with invalid single nomutex mode" do
      {:ok, path} = Temp.path()

      msg =
        "expected mode to be `:readwrite` or `:readonly`, can't use a single :nomutex mode"

      assert_raise ArgumentError, msg, fn ->
        Sqlite3.open(path, mode: :nomutex)
      end
    end

    test "opens a database with invalid list of mode" do
      {:ok, path} = Temp.path()

      msg =
        "expected mode to be `:readwrite`, `:readonly`, `:nomutex` or `:create`, but received :notarealmode"

      assert_raise ArgumentError, msg, fn ->
        Sqlite3.open(path, mode: [:notarealmode])
      end
    end

    test "opens with default create but explicit readwrite does not create" do
      {:ok, path} = Temp.path()

      # Pure readwrite modes should not create the file.
      assert {:error, _reason} = Sqlite3.open(path, mode: :readwrite)
      assert {:error, _reason} = Sqlite3.open(path, mode: [:readwrite])

      # The default (and [:readwrite, :create]) still creates.
      {:ok, conn} = Sqlite3.open(path)
      :ok = Sqlite3.close(conn)
      assert File.exists?(path)
      File.rm!(path)

      # Explicit list with create also works
      {:ok, path2} = Temp.path()
      {:ok, conn2} = Sqlite3.open(path2, mode: [:readwrite, :create])
      :ok = Sqlite3.close(conn2)
      assert File.exists?(path2)
      File.rm!(path2)
    end
  end

  describe ".close/2" do
    test "closes a database in memory" do
      {:ok, conn} = Sqlite3.open(":memory:")
      :ok = Sqlite3.close(conn)
    end

    test "closing a database multiple times works properly" do
      {:ok, conn} = Sqlite3.open(":memory:")
      :ok = Sqlite3.close(conn)
      :ok = Sqlite3.close(conn)
    end

    test "cancel then close rolls back a transaction that still has a stepped statement" do
      path = Temp.path!()

      try do
        {:ok, writer} = Sqlite3.open(path)
        :ok = Sqlite3.execute(writer, "PRAGMA journal_mode = WAL")
        :ok = Sqlite3.execute(writer, "CREATE TABLE t (id INTEGER PRIMARY KEY, a TEXT)")
        :ok = Sqlite3.execute(writer, "INSERT INTO t (a) VALUES ('committed')")

        :ok = Sqlite3.execute(writer, "BEGIN IMMEDIATE")
        :ok = Sqlite3.execute(writer, "INSERT INTO t (a) VALUES ('uncommitted')")

        {:ok, stmt} = Sqlite3.prepare(writer, "SELECT id, a FROM t ORDER BY id")
        assert {:row, [1, "committed"]} = Sqlite3.step(writer, stmt)

        :ok = Sqlite3.cancel(writer)
        assert :ok = Sqlite3.close(writer)

        {:ok, other} = Sqlite3.open(path)
        :ok = Sqlite3.set_busy_timeout(other, 0)

        assert :ok = Sqlite3.execute(other, "INSERT INTO t (a) VALUES ('after close')")

        {:ok, check} = Sqlite3.prepare(other, "SELECT a FROM t ORDER BY id")
        assert {:ok, [["committed"], ["after close"]]} = Sqlite3.fetch_all(other, check)

        :ok = Sqlite3.close(other)
      after
        File.rm(path)
        File.rm(path <> "-wal")
        File.rm(path <> "-shm")
      end
    end
  end

  describe ".execute/2" do
    test "creates a table" do
      {:ok, conn} = Sqlite3.open(":memory:")

      :ok =
        Sqlite3.execute(conn, "create table test (id integer primary key, stuff text)")

      :ok = Sqlite3.execute(conn, "insert into test (stuff) values ('This is a test')")
      {:ok, 1} = Sqlite3.last_insert_rowid(conn)
      {:ok, 1} = Sqlite3.changes(conn)
      :ok = Sqlite3.close(conn)
    end

    test "handles incorrect syntax" do
      {:ok, conn} = Sqlite3.open(":memory:")

      {:error, ~s|near "a": syntax error|} =
        Sqlite3.execute(
          conn,
          "create a dumb table test (id integer primary key, stuff text)"
        )

      {:ok, 0} = Sqlite3.changes(conn)
      :ok = Sqlite3.close(conn)
    end

    test "creates a virtual table with fts3" do
      {:ok, conn} = Sqlite3.open(":memory:")

      :ok =
        Sqlite3.execute(conn, "create virtual table things using fts3(content text)")

      :ok =
        Sqlite3.execute(conn, "insert into things(content) VALUES ('this is content')")
    end

    test "creates a virtual table with fts4" do
      {:ok, conn} = Sqlite3.open(":memory:")

      :ok =
        Sqlite3.execute(conn, "create virtual table things using fts4(content text)")

      :ok =
        Sqlite3.execute(conn, "insert into things(content) VALUES ('this is content')")
    end

    test "creates a virtual table with fts5" do
      {:ok, conn} = Sqlite3.open(":memory:")

      :ok = Sqlite3.execute(conn, "create virtual table things using fts5(content)")

      :ok =
        Sqlite3.execute(conn, "insert into things(content) VALUES ('this is content')")
    end

    test "handles unicode characters" do
      {:ok, conn} = Sqlite3.open(":memory:")

      :ok =
        Exqlite.Sqlite3.execute(
          conn,
          "create table test (id integer primary key, stuff text)"
        )

      :ok = Exqlite.Sqlite3.execute(conn, "insert into test (stuff) values ('😝')")
    end
  end

  describe ".prepare/3" do
    test "preparing a valid sql statement" do
      {:ok, conn} = Sqlite3.open(":memory:")

      :ok =
        Sqlite3.execute(conn, "create table test (id integer primary key, stuff text)")

      {:ok, statement} = Sqlite3.prepare(conn, "insert into test (stuff) values (?1)")

      assert statement
    end

    test "supports utf8 in error messages" do
      {:ok, conn} = Sqlite3.open(":memory:")
      assert {:error, "no such table: 🌍"} = Sqlite3.prepare(conn, "select * from 🌍")
    end
  end

  describe ".release/2" do
    test "double releasing a statement" do
      {:ok, conn} = Sqlite3.open(":memory:")

      :ok =
        Sqlite3.execute(conn, "create table test (id integer primary key, stuff text)")

      {:ok, statement} = Sqlite3.prepare(conn, "insert into test (stuff) values (?1)")
      :ok = Sqlite3.release(conn, statement)
      :ok = Sqlite3.release(conn, statement)
    end

    test "releasing a statement" do
      {:ok, conn} = Sqlite3.open(":memory:")

      :ok =
        Sqlite3.execute(conn, "create table test (id integer primary key, stuff text)")

      {:ok, statement} = Sqlite3.prepare(conn, "insert into test (stuff) values (?1)")
      :ok = Sqlite3.release(conn, statement)
    end

    test "releasing a nil statement" do
      {:ok, conn} = Sqlite3.open(":memory:")
      :ok = Sqlite3.release(conn, nil)
    end
  end

  describe ".bind" do
    test "binding values to a valid sql statement" do
      {:ok, conn} = Sqlite3.open(":memory:")

      :ok =
        Sqlite3.execute(conn, "create table test (id integer primary key, stuff text)")

      {:ok, statement} = Sqlite3.prepare(conn, "insert into test (stuff) values (?1)")
      :ok = Sqlite3.bind(statement, ["testing"])
    end

    test "trying to bind with incorrect amount of arguments" do
      {:ok, conn} = Sqlite3.open(":memory:")

      :ok =
        Sqlite3.execute(conn, "create table test (id integer primary key, stuff text)")

      {:ok, statement} = Sqlite3.prepare(conn, "insert into test (stuff) values (?1)")

      assert_raise ArgumentError, "expected 1 arguments, got 0", fn ->
        Sqlite3.bind(statement, [])
      end
    end

    test "binds datetime value as string" do
      {:ok, conn} = Sqlite3.open(":memory:")

      :ok =
        Sqlite3.execute(conn, "create table test (id integer primary key, stuff text)")

      {:ok, statement} = Sqlite3.prepare(conn, "insert into test (stuff) values (?1)")
      :ok = Sqlite3.bind(statement, [DateTime.utc_now()])
    end

    test "binds date value as string" do
      {:ok, conn} = Sqlite3.open(":memory:")

      :ok =
        Sqlite3.execute(conn, "create table test (id integer primary key, stuff text)")

      {:ok, statement} = Sqlite3.prepare(conn, "insert into test (stuff) values (?1)")
      :ok = Sqlite3.bind(statement, [Date.utc_today()])
    end

    test "raises an error when binding non UTC datetimes" do
      {:ok, conn} = Sqlite3.open(":memory:")

      :ok =
        Sqlite3.execute(conn, "create table test (id integer primary key, stuff text)")

      {:ok, statement} = Sqlite3.prepare(conn, "insert into test (stuff) values (?1)")

      msg = "#DateTime<2021-08-25 13:23:25+00:00 UTC Europe/Berlin> is not in UTC"

      assert_raise ArgumentError, msg, fn ->
        {:ok, dt} = DateTime.from_naive(~N[2021-08-25 13:23:25], "Etc/UTC")
        # Sneak in other timezone without a tz database
        other_tz = struct(dt, time_zone: "Europe/Berlin")

        Sqlite3.bind(statement, [other_tz])
      end
    end

    test "binds named parameters" do
      {:ok, conn} = Sqlite3.open(":memory:")

      {:ok, statement} =
        Sqlite3.prepare(conn, "select :42, @pi, :name, $👋, :blob, :null")

      :ok =
        Sqlite3.bind(statement, %{
          ":42" => 42,
          "@pi" => 3.14,
          :":name" => "Alice",
          "$👋" => "👋",
          ":blob" => {:blob, <<0, 1, 2>>},
          ~c":null" => nil
        })

      assert {:row, [42, 3.14, "Alice", "👋", <<0, 1, 2>>, nil]} =
               Sqlite3.step(conn, statement)
    end

    test "handles repeating named parameters" do
      {:ok, conn} = Sqlite3.open(":memory:")

      {:ok, statement} =
        Sqlite3.prepare(conn, "select :name, :name, :name")

      :ok =
        Sqlite3.bind(statement, %{
          ":name" => "Alice"
        })

      assert {:row, ["Alice", "Alice", "Alice"]} = Sqlite3.step(conn, statement)
    end

    test "raises an error when too few or too many named parameters" do
      {:ok, conn} = Sqlite3.open(":memory:")

      {:ok, statement} =
        Sqlite3.prepare(conn, "select :name, :age")

      assert_raise ArgumentError, ~r"expected 2 named arguments, got 1", fn ->
        Sqlite3.bind(statement, %{":name" => "Alice"})
      end

      assert_raise ArgumentError, ~r"expected 2 named arguments, got 3", fn ->
        Sqlite3.bind(statement, %{":name" => "Alice", ":age" => 30, ":extra" => "value"})
      end
    end
  end

  describe ".bind_text/3" do
    setup do
      {:ok, conn} = Sqlite3.open(":memory:", [:readonly])
      {:ok, stmt} = Sqlite3.prepare(conn, "select ?")
      {:ok, conn: conn, stmt: stmt}
    end

    test "binds text value", %{conn: conn, stmt: stmt} do
      assert :ok = Sqlite3.bind_text(stmt, 1, "hello")
      assert {:row, ["hello"]} = Sqlite3.step(conn, stmt)
    end

    test "binds emojis", %{conn: conn, stmt: stmt} do
      assert :ok = Sqlite3.bind_text(stmt, 1, "hello 👋 world 🌏")
      assert {:row, ["hello 👋 world 🌏"]} = Sqlite3.step(conn, stmt)
    end

    test "errors on invalid statement" do
      assert_raise ArgumentError, "argument error: nil", fn ->
        Sqlite3.bind_text(_not_stmt = nil, 1, "hello")
      end
    end

    test "errors on invalid index", %{stmt: stmt} do
      assert_raise Exqlite.Error, "column index out of range", fn ->
        Sqlite3.bind_text(stmt, _out_of_range = 2, "hello")
      end
    end

    test "errors on invalid text argument", %{stmt: stmt} do
      assert_raise ArgumentError, "argument error: 1", fn ->
        Sqlite3.bind_text(stmt, 1, _not_text = 1)
      end
    end
  end

  describe ".bind_blob/3" do
    setup do
      {:ok, conn} = Sqlite3.open(":memory:", [:readonly])
      {:ok, stmt} = Sqlite3.prepare(conn, "select ?")
      {:ok, conn: conn, stmt: stmt}
    end

    test "binds binary value", %{conn: conn, stmt: stmt} do
      assert :ok = Sqlite3.bind_blob(stmt, 1, <<0, 0, 0>>)
      assert {:row, [<<0, 0, 0>>]} = Sqlite3.step(conn, stmt)
    end

    test "errors on invalid statement" do
      assert_raise ArgumentError, "argument error: nil", fn ->
        Sqlite3.bind_blob(_not_stmt = nil, 1, "hello")
      end
    end

    test "errors on invalid index", %{stmt: stmt} do
      assert_raise Exqlite.Error, "column index out of range", fn ->
        Sqlite3.bind_blob(stmt, _out_of_range = 2, "hello")
      end
    end

    test "errors on invalid blob argument", %{stmt: stmt} do
      assert_raise ArgumentError, "argument error: 1", fn ->
        Sqlite3.bind_blob(stmt, 1, _not_binary = 1)
      end
    end
  end

  describe ".bind_integer/3" do
    setup do
      {:ok, conn} = Sqlite3.open(":memory:", [:readonly])
      {:ok, stmt} = Sqlite3.prepare(conn, "select ?")
      {:ok, conn: conn, stmt: stmt}
    end

    test "binds integer value", %{conn: conn, stmt: stmt} do
      assert :ok = Sqlite3.bind_integer(stmt, 1, 42)
      assert {:row, [42]} = Sqlite3.step(conn, stmt)
    end

    test "binds integers larger than INT32_MAX", %{conn: conn, stmt: stmt} do
      assert :ok = Sqlite3.bind_integer(stmt, 1, 0xFFFFFFFF + 1)
      assert {:row, [0x100000000]} = Sqlite3.step(conn, stmt)
    end

    test "errors on invalid statement" do
      assert_raise ArgumentError, "argument error: nil", fn ->
        Sqlite3.bind_integer(_not_stmt = nil, 1, 42)
      end
    end

    test "errors on invalid index", %{stmt: stmt} do
      assert_raise Exqlite.Error, "column index out of range", fn ->
        Sqlite3.bind_integer(stmt, _out_of_range = 2, 42)
      end
    end

    test "errors on invalid blob argument", %{stmt: stmt} do
      assert_raise ArgumentError, "argument error: \"42\"", fn ->
        Sqlite3.bind_integer(stmt, 1, _not_integer = "42")
      end
    end
  end

  describe ".bind_float/3" do
    setup do
      {:ok, conn} = Sqlite3.open(":memory:", [:readonly])
      {:ok, stmt} = Sqlite3.prepare(conn, "select ?")
      {:ok, conn: conn, stmt: stmt}
    end

    test "binds float value", %{conn: conn, stmt: stmt} do
      assert :ok = Sqlite3.bind_float(stmt, 1, 3.14)
      assert {:row, [3.14]} = Sqlite3.step(conn, stmt)
    end

    test "errors on invalid statement" do
      assert_raise ArgumentError, "argument error: nil", fn ->
        Sqlite3.bind_float(_not_stmt = nil, 1, 3.14)
      end
    end

    test "errors on invalid index", %{stmt: stmt} do
      assert_raise Exqlite.Error, "column index out of range", fn ->
        Sqlite3.bind_float(stmt, _out_of_range = 2, 3.14)
      end
    end

    test "errors on invalid blob argument", %{stmt: stmt} do
      assert_raise ArgumentError, "argument error: \"3.14\"", fn ->
        Sqlite3.bind_float(stmt, 1, _not_float = "3.14")
      end
    end
  end

  describe ".bind_null/2" do
    setup do
      {:ok, conn} = Sqlite3.open(":memory:", [:readonly])
      {:ok, stmt} = Sqlite3.prepare(conn, "select ?")
      {:ok, conn: conn, stmt: stmt}
    end

    test "binds null value", %{conn: conn, stmt: stmt} do
      assert :ok = Sqlite3.bind_null(stmt, 1)
      assert {:row, [nil]} = Sqlite3.step(conn, stmt)
    end

    test "errors on invalid statement" do
      assert_raise ArgumentError, "argument error: nil", fn ->
        Sqlite3.bind_null(_not_stmt = nil, 1)
      end
    end

    test "errors on invalid index", %{stmt: stmt} do
      assert_raise Exqlite.Error, "column index out of range", fn ->
        Sqlite3.bind_null(stmt, _out_of_range = 2)
      end
    end
  end

  describe ".columns/2" do
    test "returns the column definitions" do
      {:ok, conn} = Sqlite3.open(":memory:")

      :ok =
        Sqlite3.execute(conn, "create table test (id integer primary key, stuff text)")

      {:ok, statement} = Sqlite3.prepare(conn, "select id, stuff from test")

      {:ok, columns} = Sqlite3.columns(conn, statement)

      assert ["id", "stuff"] == columns
    end

    test "supports utf8 column names" do
      {:ok, conn} = Sqlite3.open(":memory:")
      :ok = Sqlite3.execute(conn, "create table test(👋 text, ✍️ text)")
      {:ok, statement} = Sqlite3.prepare(conn, "select * from test")
      assert {:ok, ["👋", "✍️"]} = Sqlite3.columns(conn, statement)
    end

    test "raises exception when statement was prepared for another connection" do
      {:ok, connection_a} = Sqlite3.open(":memory:")
      {:ok, connection_b} = Sqlite3.open(":memory:")

      {:ok, statement_b} = Sqlite3.prepare(connection_b, "select 'connection b'")

      assert_raise(
        ArgumentError,
        "Statement was prepared for a different connection, which is illegal",
        fn ->
          Sqlite3.columns(connection_a, statement_b)
        end
      )
    end
  end

  describe ".step/2" do
    test "returns results" do
      {:ok, conn} = Sqlite3.open(":memory:")

      :ok =
        Sqlite3.execute(conn, "create table test (id integer primary key, stuff text)")

      :ok = Sqlite3.execute(conn, "insert into test (stuff) values ('This is a test')")
      {:ok, 1} = Sqlite3.last_insert_rowid(conn)
      :ok = Sqlite3.execute(conn, "insert into test (stuff) values ('Another test')")
      {:ok, 2} = Sqlite3.last_insert_rowid(conn)

      {:ok, statement} =
        Sqlite3.prepare(conn, "select id, stuff from test order by id asc")

      {:row, columns} = Sqlite3.step(conn, statement)
      assert [1, "This is a test"] == columns
      {:row, columns} = Sqlite3.step(conn, statement)
      assert [2, "Another test"] == columns
      assert :done = Sqlite3.step(conn, statement)

      {:row, columns} = Sqlite3.step(conn, statement)
      assert [1, "This is a test"] == columns
      {:row, columns} = Sqlite3.step(conn, statement)
      assert [2, "Another test"] == columns
      assert :done = Sqlite3.step(conn, statement)
    end

    test "returns no results" do
      {:ok, conn} = Sqlite3.open(":memory:")

      :ok =
        Sqlite3.execute(conn, "create table test (id integer primary key, stuff text)")

      {:ok, statement} = Sqlite3.prepare(conn, "select id, stuff from test")
      assert :done = Sqlite3.step(conn, statement)
    end

    test "works with insert" do
      {:ok, conn} = Sqlite3.open(":memory:")

      :ok =
        Sqlite3.execute(conn, "create table test (id integer primary key, stuff text)")

      {:ok, statement} = Sqlite3.prepare(conn, "insert into test (stuff) values (?1)")
      :ok = Sqlite3.bind(statement, ["this is a test"])
      assert :done == Sqlite3.step(conn, statement)
    end

    test "bind raises an exception" do
      {:ok, conn} = Sqlite3.open(":memory:")

      :ok =
        Sqlite3.execute(conn, "create table test (id integer primary key, stuff text)")

      {:ok, statement} = Sqlite3.prepare(conn, "insert into test (stuff) values (?1)")

      assert_raise ArgumentError,
                   "unsupported type: %ArgumentError{message: \"argument error\"}",
                   fn -> Sqlite3.bind(statement, [%ArgumentError{}]) end
    end

    test "raises exception when statement was prepared for another connection" do
      {:ok, connection_a} = Sqlite3.open(":memory:")
      {:ok, connection_b} = Sqlite3.open(":memory:")

      {:ok, statement_b} = Sqlite3.prepare(connection_b, "select 'connection b'")

      assert_raise(
        ArgumentError,
        "Statement was prepared for a different connection, which is illegal",
        fn ->
          Sqlite3.step(connection_a, statement_b)
        end
      )
    end
  end

  describe ".multi_step/3" do
    test "returns results" do
      {:ok, conn} = Sqlite3.open(":memory:")

      :ok =
        Sqlite3.execute(conn, "create table test (id integer primary key, stuff text)")

      :ok = Sqlite3.execute(conn, "insert into test (stuff) values ('one')")
      :ok = Sqlite3.execute(conn, "insert into test (stuff) values ('two')")
      :ok = Sqlite3.execute(conn, "insert into test (stuff) values ('three')")
      :ok = Sqlite3.execute(conn, "insert into test (stuff) values ('four')")
      :ok = Sqlite3.execute(conn, "insert into test (stuff) values ('five')")
      :ok = Sqlite3.execute(conn, "insert into test (stuff) values ('six')")

      {:ok, statement} =
        Sqlite3.prepare(conn, "select id, stuff from test order by id asc")

      {:rows, rows} = Sqlite3.multi_step(conn, statement, 4)
      assert rows == [[1, "one"], [2, "two"], [3, "three"], [4, "four"]]

      {:done, rows} = Sqlite3.multi_step(conn, statement, 4)
      assert rows == [[5, "five"], [6, "six"]]
    end

    test "raises exception when statement was prepared for another connection" do
      {:ok, connection_a} = Sqlite3.open(":memory:")
      {:ok, connection_b} = Sqlite3.open(":memory:")

      {:ok, statement_b} = Sqlite3.prepare(connection_b, "select 'connection b'")

      assert_raise(
        ArgumentError,
        "Statement was prepared for a different connection, which is illegal",
        fn ->
          Sqlite3.multi_step(connection_a, statement_b)
        end
      )
    end
  end

  describe ".multi_step/2" do
    test "returns results" do
      {:ok, conn} = Sqlite3.open(":memory:")

      :ok =
        Sqlite3.execute(conn, "create table test (id integer primary key, stuff text)")

      :ok = Sqlite3.execute(conn, "insert into test (stuff) values ('one')")
      :ok = Sqlite3.execute(conn, "insert into test (stuff) values ('two')")
      :ok = Sqlite3.execute(conn, "insert into test (stuff) values ('three')")
      :ok = Sqlite3.execute(conn, "insert into test (stuff) values ('four')")
      :ok = Sqlite3.execute(conn, "insert into test (stuff) values ('five')")
      :ok = Sqlite3.execute(conn, "insert into test (stuff) values ('six')")

      {:ok, statement} =
        Sqlite3.prepare(conn, "select id, stuff from test order by id asc")

      {:done, rows} = Sqlite3.multi_step(conn, statement)

      assert rows == [
               [1, "one"],
               [2, "two"],
               [3, "three"],
               [4, "four"],
               [5, "five"],
               [6, "six"]
             ]
    end
  end

  describe "working with prepared statements after close" do
    test "returns proper error" do
      {:ok, conn} = Sqlite3.open(":memory:")

      :ok =
        Sqlite3.execute(conn, "create table test (id integer primary key, stuff text)")

      {:ok, statement} = Sqlite3.prepare(conn, "insert into test (stuff) values (?1)")
      :ok = Sqlite3.close(conn)
      :ok = Sqlite3.bind(statement, ["this is a test"])

      assert {:error, :connection_closed} =
               Sqlite3.execute(
                 conn,
                 "create table test (id integer primary key, stuff text)"
               )

      assert :done == Sqlite3.step(conn, statement)
    end
  end

  describe "serialize and deserialize" do
    test "serialize a database to binary and deserialize to new database" do
      {:ok, path} = Temp.path()
      {:ok, conn} = Sqlite3.open(path)

      :ok =
        Sqlite3.execute(conn, "create table test(id integer primary key, stuff text)")

      assert {:ok, binary} = Sqlite3.serialize(conn, "main")
      assert is_binary(binary)
      Sqlite3.close(conn)
      File.rm(path)

      {:ok, conn} = Sqlite3.open(":memory:")
      assert :ok = Sqlite3.deserialize(conn, "main", binary)

      assert :ok =
               Sqlite3.execute(conn, "insert into test(id, stuff) values (1, 'hello')")

      assert {:ok, statement} = Sqlite3.prepare(conn, "select id, stuff from test")
      assert {:row, [1, "hello"]} = Sqlite3.step(conn, statement)
    end
  end

  describe "set_update_hook/2" do
    defmodule ChangeListener do
      use GenServer

      def start_link({parent, name}),
        do: GenServer.start_link(__MODULE__, {parent, name})

      def init({parent, name}), do: {:ok, {parent, name}}

      def handle_info({_action, _db, _table, _row_id} = change, {parent, name}) do
        send(parent, {change, name})
        {:noreply, {parent, name}}
      end
    end

    setup do
      {:ok, path} = Temp.path()
      {:ok, conn} = Sqlite3.open(path)
      :ok = Sqlite3.execute(conn, "create table test(num integer)")

      on_exit(fn ->
        Sqlite3.close(conn)
        File.rm(path)
      end)

      [conn: conn, path: path]
    end

    test "can listen to data change notifications", context do
      {:ok, listener_pid} = ChangeListener.start_link({self(), :listener})
      Sqlite3.set_update_hook(context.conn, listener_pid)

      :ok = Sqlite3.execute(context.conn, "insert into test(num) values (10)")
      :ok = Sqlite3.execute(context.conn, "insert into test(num) values (11)")
      :ok = Sqlite3.execute(context.conn, "update test set num = 1000")
      :ok = Sqlite3.execute(context.conn, "delete from test where num = 1000")

      assert_receive {{:insert, "main", "test", 1}, _}, 1000
      assert_receive {{:insert, "main", "test", 2}, _}, 1000
      assert_receive {{:update, "main", "test", 1}, _}, 1000
      assert_receive {{:update, "main", "test", 2}, _}, 1000
      assert_receive {{:delete, "main", "test", 1}, _}, 1000
      assert_receive {{:delete, "main", "test", 2}, _}, 1000
    end

    test "only one pid can listen at a time", context do
      {:ok, listener1_pid} = ChangeListener.start_link({self(), :listener1})
      {:ok, listener2_pid} = ChangeListener.start_link({self(), :listener2})

      Sqlite3.set_update_hook(context.conn, listener1_pid)
      :ok = Sqlite3.execute(context.conn, "insert into test(num) values (10)")
      assert_receive {{:insert, "main", "test", 1}, :listener1}, 1000

      Sqlite3.set_update_hook(context.conn, listener2_pid)
      :ok = Sqlite3.execute(context.conn, "insert into test(num) values (10)")
      assert_receive {{:insert, "main", "test", 2}, :listener2}, 1000
      refute_receive {{:insert, "main", "test", 2}, :listener1}, 1000
    end

    test "notifications don't cross connections", context do
      {:ok, listener_pid} = ChangeListener.start_link({self(), :listener})
      {:ok, new_conn} = Sqlite3.open(context.path)
      Sqlite3.set_update_hook(new_conn, listener_pid)
      :ok = Sqlite3.execute(context.conn, "insert into test(num) values (10)")
      refute_receive {{:insert, "main", "test", 1}, _}, 1000
    end
  end

  describe "set_authorizer/2" do
    setup do
      {:ok, path} = Temp.path()
      {:ok, conn} = Sqlite3.open(path)
      :ok = Sqlite3.execute(conn, "create table test(num integer)")

      {:ok, other_path} = Temp.path()
      {:ok, other_conn} = Sqlite3.open(other_path)
      :ok = Sqlite3.execute(other_conn, "create table other(val text)")
      :ok = Sqlite3.execute(other_conn, "insert into other values ('secret')")
      Sqlite3.close(other_conn)

      on_exit(fn ->
        Sqlite3.close(conn)
        File.rm(path)
        File.rm(other_path)
      end)

      [conn: conn, other_path: other_path]
    end

    test "denies ATTACH when :attach is in deny list", context do
      :ok = Sqlite3.set_authorizer(context.conn, [:attach])

      assert {:error, "not authorized"} =
               Sqlite3.execute(
                 context.conn,
                 "ATTACH DATABASE '#{context.other_path}' AS other_db"
               )
    end

    test "allows normal operations when only :attach is denied", context do
      :ok = Sqlite3.set_authorizer(context.conn, [:attach])
      :ok = Sqlite3.execute(context.conn, "insert into test values (42)")

      {:ok, stmt} = Sqlite3.prepare(context.conn, "select * from test")
      assert {:row, [42]} = Sqlite3.step(context.conn, stmt)
      Sqlite3.release(context.conn, stmt)
    end

    test "clears authorizer with empty deny list", context do
      :ok = Sqlite3.set_authorizer(context.conn, [:attach])

      assert {:error, "not authorized"} =
               Sqlite3.execute(
                 context.conn,
                 "ATTACH DATABASE '#{context.other_path}' AS other_db"
               )

      :ok = Sqlite3.set_authorizer(context.conn, [])

      assert :ok =
               Sqlite3.execute(
                 context.conn,
                 "ATTACH DATABASE '#{context.other_path}' AS other_db2"
               )
    end

    test "denies multiple action types", context do
      :ok = Sqlite3.set_authorizer(context.conn, [:attach, :detach, :pragma])

      assert {:error, "not authorized"} =
               Sqlite3.execute(
                 context.conn,
                 "ATTACH DATABASE '#{context.other_path}' AS other_db"
               )

      assert {:error, "not authorized"} =
               Sqlite3.execute(context.conn, "PRAGMA table_info(test)")
    end

    test "denies savepoint (high action code)", context do
      :ok = Sqlite3.set_authorizer(context.conn, [:savepoint])
      assert {:error, "not authorized"} = Sqlite3.execute(context.conn, "SAVEPOINT sp1")
    end

    test "does not clear existing authorizer on invalid input", context do
      :ok = Sqlite3.set_authorizer(context.conn, [:attach])

      # Bad atom should raise without clearing the existing :attach deny
      assert_raise ArgumentError, fn ->
        Sqlite3.set_authorizer(context.conn, [:attach, :not_a_real_action])
      end

      # Original authorizer should still be active
      assert {:error, "not authorized"} =
               Sqlite3.execute(
                 context.conn,
                 "ATTACH DATABASE '#{context.other_path}' AS other_db"
               )
    end

    test "ensure long atoms are handled", context do
      assert_raise ArgumentError, fn ->
        Sqlite3.set_authorizer(context.conn, [
          :aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaabbbbbbbbbb
        ])
      end
    end

    test "denies all action codes at once without segfault", context do
      all_actions = [
        :create_index,
        :create_table,
        :create_temp_index,
        :create_temp_table,
        :create_temp_trigger,
        :create_temp_view,
        :create_trigger,
        :create_view,
        :delete,
        :drop_index,
        :drop_table,
        :drop_temp_index,
        :drop_temp_table,
        :drop_temp_trigger,
        :drop_temp_view,
        :drop_trigger,
        :drop_view,
        :insert,
        :pragma,
        :read,
        :select,
        :transaction,
        :update,
        :attach,
        :detach,
        :alter_table,
        :reindex,
        :analyze,
        :create_vtable,
        :drop_vtable,
        :function,
        :savepoint,
        :recursive
      ]

      :ok = Sqlite3.set_authorizer(context.conn, all_actions)

      assert {:error, "not authorized"} =
               Sqlite3.execute(context.conn, "ATTACH DATABASE ':memory:' AS x")

      assert {:error, "not authorized"} = Sqlite3.execute(context.conn, "SAVEPOINT sp1")

      # Clear and verify normal operations work again
      :ok = Sqlite3.set_authorizer(context.conn, [])
      :ok = Sqlite3.execute(context.conn, "insert into test values (99)")
    end

    test "raises for invalid action atoms", context do
      assert_raise ArgumentError, fn ->
        Sqlite3.set_authorizer(context.conn, [:not_a_real_action])
      end
    end
  end

  describe "set_log_hook/1" do
    setup do
      {:ok, conn} = Sqlite3.open(":memory:")
      on_exit(fn -> Sqlite3.close(conn) end)
      {:ok, conn: conn}
    end

    test "can receive errors", %{conn: conn} do
      assert :ok = Sqlite3.set_log_hook(self())

      assert {:error, "near \"some\": syntax error"} =
               Sqlite3.prepare(conn, "some invalid sql")

      assert_syntax_error_log("some invalid sql")
    end

    test "only one pid can listen at a time", %{conn: conn} do
      assert :ok = Sqlite3.set_log_hook(self())

      task =
        Task.async(fn ->
          :ok = Sqlite3.set_log_hook(self())

          assert {:error, "near \"some\": syntax error"} =
                   Sqlite3.prepare(conn, "some invalid sql")

          assert_syntax_error_log("some invalid sql")
        end)

      Task.await(task)

      # The hook is process-global, so a notice from another connection is
      # not evidence that two pids received this statement's log.
      refute_receive {:log, 1, "near \"some\": syntax error in \"some invalid sql\""},
                     200
    end

    test "receives notifications from all connections", %{conn: conn1} do
      assert :ok = Sqlite3.set_log_hook(self())
      assert {:ok, conn2} = Sqlite3.open(":memory:")
      on_exit(fn -> Sqlite3.close(conn2) end)

      assert {:error, _reason} = Sqlite3.prepare(conn1, "some invalid sql 1")
      assert_syntax_error_log("some invalid sql 1")

      assert {:error, _reason} = Sqlite3.prepare(conn2, "some invalid sql 2")
      assert_syntax_error_log("some invalid sql 2")
    end
  end

  describe ".interrupt/1" do
    test "double interrupting a connection" do
      {:ok, conn} = Sqlite3.open(":memory:")

      :ok = Sqlite3.interrupt(conn)
      :ok = Sqlite3.interrupt(conn)
    end

    test "interrupting a nil connection" do
      :ok = Sqlite3.interrupt(nil)
    end

    test "interrupting a long running query and able to close a connection" do
      {:ok, conn} = Sqlite3.open(":memory:")

      spawn(fn ->
        :ok =
          Sqlite3.execute(
            conn,
            "WITH RECURSIVE r(i) AS ( VALUES(0) UNION ALL SELECT i FROM r LIMIT 1000000000 ) SELECT i FROM r WHERE i = 1;"
          )
      end)

      Process.sleep(100)
      :ok = Sqlite3.interrupt(conn)
      Process.sleep(100)
      :ok = Sqlite3.close(conn)
    end

    test "concurrent interrupt and close does not segfault" do
      for _ <- 1..500 do
        {:ok, conn} = Sqlite3.open(":memory:")
        task = Task.async(fn -> Sqlite3.interrupt(conn) end)
        Sqlite3.close(conn)
        Task.await(task, 1000)
      end
    end

    test "concurrent cancel and close does not segfault" do
      for _ <- 1..500 do
        {:ok, conn} = Sqlite3.open(":memory:")
        task = Task.async(fn -> Sqlite3.cancel(conn) end)
        Sqlite3.close(conn)
        Task.await(task, 1000)
      end
    end

    test "concurrent double close does not segfault" do
      for _ <- 1..200 do
        {:ok, conn} = Sqlite3.open(":memory:")
        parent = self()
        spawn(fn -> send(parent, {:a, Sqlite3.close(conn)}) end)
        spawn(fn -> send(parent, {:b, Sqlite3.close(conn)}) end)
        assert_receive {:a, :ok}, 1000
        assert_receive {:b, :ok}, 1000
      end
    end

    test "last_insert_rowid after close does not segfault" do
      for _ <- 1..100 do
        {:ok, conn} = Sqlite3.open(":memory:")
        :ok = Sqlite3.execute(conn, "create table t (id integer primary key)")
        :ok = Sqlite3.execute(conn, "insert into t values (1)")
        {:ok, 1} = Sqlite3.last_insert_rowid(conn)
        :ok = Sqlite3.close(conn)
        assert {:error, :connection_closed} = Sqlite3.last_insert_rowid(conn)
      end
    end

    test "concurrent close and transaction_status does not segfault" do
      for _ <- 1..500 do
        {:ok, conn} = Sqlite3.open(":memory:")
        parent = self()
        spawn(fn -> send(parent, {:a, Sqlite3.close(conn)}) end)
        spawn(fn -> send(parent, {:b, Sqlite3.transaction_status(conn)}) end)
        assert_receive {:a, :ok}, 1000
        assert_receive {:b, _}, 1000
      end
    end

    test "concurrent close and changes does not segfault" do
      for _ <- 1..500 do
        {:ok, conn} = Sqlite3.open(":memory:")
        parent = self()
        spawn(fn -> send(parent, {:a, Sqlite3.close(conn)}) end)
        spawn(fn -> send(parent, {:b, Sqlite3.changes(conn)}) end)
        assert_receive {:a, :ok}, 1000
        assert_receive {:b, _}, 1000
      end
    end

    test "serialize after close does not segfault" do
      for _ <- 1..50 do
        {:ok, conn} = Sqlite3.open(":memory:")
        :ok = Sqlite3.close(conn)
        assert {:error, _} = Sqlite3.serialize(conn, "main")
      end
    end

    test "enable_load_extension after close does not segfault" do
      for _ <- 1..50 do
        {:ok, conn} = Sqlite3.open(":memory:")
        :ok = Sqlite3.close(conn)
        assert {:error, _} = Sqlite3.enable_load_extension(conn, false)
      end
    end

    test "deserialize after close does not segfault" do
      {:ok, src} = Sqlite3.open(":memory:")
      {:ok, data} = Sqlite3.serialize(src, "main")
      :ok = Sqlite3.close(src)

      for _ <- 1..50 do
        {:ok, conn} = Sqlite3.open(":memory:")
        :ok = Sqlite3.close(conn)
        assert {:error, _} = Sqlite3.deserialize(conn, "main", data)
      end
    end

    test "deserialize malloc failure releases the connection lock" do
      {:ok, conn} = Sqlite3.open(":memory:")

      assert {:error, _} = Sqlite3.deserialize(conn, "main", <<>>)

      task = Task.async(fn -> Sqlite3.close(conn) end)
      result = Task.yield(task, 500)
      Task.shutdown(task, :brutal_kill)

      assert {:ok, :ok} = result,
             "close deadlocked after failed deserialize (lock not released)"
    end

    test "set_update_hook after close does not segfault" do
      for _ <- 1..50 do
        {:ok, conn} = Sqlite3.open(":memory:")
        :ok = Sqlite3.close(conn)
        assert {:error, _} = Sqlite3.set_update_hook(conn, self())
      end
    end

    test "errmsg conn after close does not segfault" do
      for _ <- 1..50 do
        {:ok, conn} = Sqlite3.open(":memory:")
        :ok = Sqlite3.close(conn)
        assert {:error, _} = Sqlite3NIF.errmsg(conn)
      end
    end

    test "errmsg stmt after release returns nil" do
      for _ <- 1..50 do
        {:ok, conn} = Sqlite3.open(":memory:")
        {:ok, stmt} = Sqlite3.prepare(conn, "select 1")
        :ok = Sqlite3.release(conn, stmt)
        assert nil == Sqlite3NIF.errmsg(stmt)
        :ok = Sqlite3.close(conn)
      end
    end

    test "bind after release returns error" do
      for _ <- 1..50 do
        {:ok, conn} = Sqlite3.open(":memory:")
        {:ok, stmt} = Sqlite3.prepare(conn, "select ?")
        :ok = Sqlite3.release(conn, stmt)
        assert {:error, :invalid_statement} = Sqlite3.bind(stmt, [42])
        :ok = Sqlite3.close(conn)
      end
    end
  end

  describe ".step, .columns, .multi_step, .reset, .bind_* after release" do
    test "step after release does not segfault" do
      for _ <- 1..50 do
        {:ok, conn} = Sqlite3.open(":memory:")
        :ok = Sqlite3.execute(conn, "create table t (x integer)")
        {:ok, stmt} = Sqlite3.prepare(conn, "select * from t")
        :ok = Sqlite3.release(conn, stmt)
        assert {:error, _} = Sqlite3.step(conn, stmt)
        :ok = Sqlite3.close(conn)
      end
    end

    test "columns after release does not segfault" do
      for _ <- 1..50 do
        {:ok, conn} = Sqlite3.open(":memory:")
        :ok = Sqlite3.execute(conn, "create table t (x integer)")
        {:ok, stmt} = Sqlite3.prepare(conn, "select * from t")
        :ok = Sqlite3.release(conn, stmt)
        assert {:error, _} = Sqlite3.columns(conn, stmt)
        :ok = Sqlite3.close(conn)
      end
    end

    test "multi_step after release does not segfault" do
      for _ <- 1..50 do
        {:ok, conn} = Sqlite3.open(":memory:")
        :ok = Sqlite3.execute(conn, "create table t (x integer)")
        {:ok, stmt} = Sqlite3.prepare(conn, "select * from t")
        :ok = Sqlite3.release(conn, stmt)
        assert {:error, _} = Sqlite3.multi_step(conn, stmt, 10)
        :ok = Sqlite3.close(conn)
      end
    end

    test "reset after release does not segfault" do
      for _ <- 1..50 do
        {:ok, conn} = Sqlite3.open(":memory:")
        :ok = Sqlite3.execute(conn, "create table t (x integer)")
        {:ok, stmt} = Sqlite3.prepare(conn, "select * from t")
        :ok = Sqlite3.release(conn, stmt)
        assert {:error, _} = Sqlite3.reset(stmt)
        :ok = Sqlite3.close(conn)
      end
    end

    test "bind_parameter_count after release does not segfault" do
      for _ <- 1..50 do
        {:ok, conn} = Sqlite3.open(":memory:")
        {:ok, stmt} = Sqlite3.prepare(conn, "select ?")
        :ok = Sqlite3.release(conn, stmt)
        assert {:error, _} = Sqlite3.bind_parameter_count(stmt)
        :ok = Sqlite3.close(conn)
      end
    end

    test "bind_text after release does not segfault" do
      for _ <- 1..50 do
        {:ok, conn} = Sqlite3.open(":memory:")
        {:ok, stmt} = Sqlite3.prepare(conn, "select ?")
        :ok = Sqlite3.release(conn, stmt)

        try do
          Sqlite3.bind_text(stmt, 1, "hello")
        rescue
          _ -> :ok
        end

        :ok = Sqlite3.close(conn)
      end
    end

    test "bind_integer after release does not segfault" do
      for _ <- 1..50 do
        {:ok, conn} = Sqlite3.open(":memory:")
        {:ok, stmt} = Sqlite3.prepare(conn, "select ?")
        :ok = Sqlite3.release(conn, stmt)

        try do
          Sqlite3.bind_integer(stmt, 1, 42)
        rescue
          _ -> :ok
        end

        :ok = Sqlite3.close(conn)
      end
    end
  end

  # -- Busy timeout baseline behavior ------------------------------------------

  describe "busy_timeout behavior" do
    defp with_file_db(fun) do
      path = Temp.path!()

      try do
        fun.(path)
      after
        File.rm(path)
        File.rm(path <> "-wal")
        File.rm(path <> "-shm")
      end
    end

    defp setup_write_conflict(path, opts) do
      busy_timeout = Keyword.get(opts, :busy_timeout, 2000)

      {:ok, db1} = Sqlite3.open(path)
      {:ok, db2} = Sqlite3.open(path)

      :ok = Sqlite3.execute(db1, "PRAGMA journal_mode=WAL")
      :ok = Sqlite3.execute(db1, "CREATE TABLE t (i INTEGER)")
      :ok = Sqlite3.execute(db1, "INSERT INTO t VALUES(1)")

      :ok = Sqlite3.set_busy_timeout(db2, busy_timeout)

      # db1 grabs exclusive write lock
      :ok = Sqlite3.execute(db1, "BEGIN IMMEDIATE")
      :ok = Sqlite3.execute(db1, "INSERT INTO t VALUES(2)")

      {db1, db2}
    end

    test "second writer waits ~busy_timeout before returning error" do
      with_file_db(fn path ->
        {db1, db2} = setup_write_conflict(path, busy_timeout: 500)

        {elapsed_us, result} =
          :timer.tc(fn -> Sqlite3.execute(db2, "INSERT INTO t VALUES(3)") end)

        elapsed_ms = div(elapsed_us, 1000)

        assert {:error, _msg} = result

        assert elapsed_ms >= 300,
               "returned too quickly (#{elapsed_ms}ms), expected ~500ms delay"

        assert elapsed_ms < 3000, "took too long (#{elapsed_ms}ms)"

        :ok = Sqlite3.execute(db1, "ROLLBACK")
        Sqlite3.close(db1)
        Sqlite3.close(db2)
      end)
    end

    test "busy_timeout=0 returns error immediately" do
      with_file_db(fn path ->
        {db1, db2} = setup_write_conflict(path, busy_timeout: 0)

        {elapsed_us, result} =
          :timer.tc(fn -> Sqlite3.execute(db2, "INSERT INTO t VALUES(3)") end)

        elapsed_ms = div(elapsed_us, 1000)

        assert {:error, _msg} = result

        assert elapsed_ms < 100,
               "busy_timeout=0 should return immediately, took #{elapsed_ms}ms"

        :ok = Sqlite3.execute(db1, "ROLLBACK")
        Sqlite3.close(db1)
        Sqlite3.close(db2)
      end)
    end

    test "multi_step returns :busy on write conflict with timeout=0" do
      with_file_db(fn path ->
        {db1, db2} = setup_write_conflict(path, busy_timeout: 0)

        {:ok, stmt} = Sqlite3.prepare(db2, "INSERT INTO t VALUES(3)")
        result = Sqlite3.multi_step(db2, stmt, 1)

        assert result == :busy

        :ok = Sqlite3.execute(db1, "ROLLBACK")
        Sqlite3.close(db1)
        Sqlite3.close(db2)
      end)
    end

    test "step returns :busy on write conflict with timeout=0" do
      with_file_db(fn path ->
        {db1, db2} = setup_write_conflict(path, busy_timeout: 0)

        {:ok, stmt} = Sqlite3.prepare(db2, "INSERT INTO t VALUES(3)")
        result = Sqlite3.step(db2, stmt)

        assert result == :busy

        :ok = Sqlite3.execute(db1, "ROLLBACK")
        Sqlite3.close(db1)
        Sqlite3.close(db2)
      end)
    end
  end

  # -- New NIF: set_busy_timeout/2 ---------------------------------------------

  describe ".set_busy_timeout/2" do
    test "sets busy timeout and returns :ok" do
      {:ok, conn} = Sqlite3.open(":memory:")

      assert :ok = Sqlite3.set_busy_timeout(conn, 5000)

      Sqlite3.close(conn)
    end

    test "closed connection returns connection_closed" do
      {:ok, conn} = Sqlite3.open(":memory:")
      :ok = Sqlite3.close(conn)

      assert {:error, :connection_closed} = Sqlite3.set_busy_timeout(conn, 5000)
    end

    test "concurrent close and set_busy_timeout does not segfault" do
      for timeout_ms <- [0, 1, 50, 5_000], _ <- 1..100 do
        {:ok, conn} = Sqlite3.open(":memory:")
        parent = self()

        spawn(fn -> send(parent, {:close, Sqlite3.close(conn)}) end)

        spawn(fn ->
          send(parent, {:busy_timeout, Sqlite3.set_busy_timeout(conn, timeout_ms)})
        end)

        assert_receive {:close, :ok}, 1000

        assert_receive {:busy_timeout, result}, 1000
        assert result in [:ok, {:error, :connection_closed}]
      end
    end

    test "timeout of 0 causes immediate SQLITE_BUSY" do
      with_file_db(fn path ->
        {:ok, db1} = Sqlite3.open(path)
        {:ok, db2} = Sqlite3.open(path)

        :ok = Sqlite3.execute(db1, "PRAGMA journal_mode=WAL")
        :ok = Sqlite3.execute(db1, "CREATE TABLE t (i INTEGER)")
        :ok = Sqlite3.execute(db1, "INSERT INTO t VALUES(1)")

        :ok = Sqlite3.set_busy_timeout(db2, 0)

        :ok = Sqlite3.execute(db1, "BEGIN IMMEDIATE")
        :ok = Sqlite3.execute(db1, "INSERT INTO t VALUES(2)")

        {elapsed_us, result} =
          :timer.tc(fn -> Sqlite3.execute(db2, "INSERT INTO t VALUES(3)") end)

        elapsed_ms = div(elapsed_us, 1000)

        assert {:error, _} = result
        assert elapsed_ms < 100

        :ok = Sqlite3.execute(db1, "ROLLBACK")
        Sqlite3.close(db1)
        Sqlite3.close(db2)
      end)
    end

    test "custom timeout delays before SQLITE_BUSY" do
      with_file_db(fn path ->
        {:ok, db1} = Sqlite3.open(path)
        {:ok, db2} = Sqlite3.open(path)

        :ok = Sqlite3.execute(db1, "PRAGMA journal_mode=WAL")
        :ok = Sqlite3.execute(db1, "CREATE TABLE t (i INTEGER)")
        :ok = Sqlite3.execute(db1, "INSERT INTO t VALUES(1)")

        :ok = Sqlite3.set_busy_timeout(db2, 500)

        :ok = Sqlite3.execute(db1, "BEGIN IMMEDIATE")
        :ok = Sqlite3.execute(db1, "INSERT INTO t VALUES(2)")

        {elapsed_us, result} =
          :timer.tc(fn -> Sqlite3.execute(db2, "INSERT INTO t VALUES(3)") end)

        elapsed_ms = div(elapsed_us, 1000)

        assert {:error, _} = result
        assert elapsed_ms >= 300, "returned too quickly (#{elapsed_ms}ms)"
        assert elapsed_ms < 3000, "took too long (#{elapsed_ms}ms)"

        :ok = Sqlite3.execute(db1, "ROLLBACK")
        Sqlite3.close(db1)
        Sqlite3.close(db2)
      end)
    end
  end

  describe ".set_progress_handler_steps/2" do
    test "accepts disabling and re-enabling the progress handler" do
      {:ok, conn} = Sqlite3.open(":memory:")

      assert :ok = Sqlite3.set_progress_handler_steps(conn, -1)
      assert :ok = Sqlite3.set_progress_handler_steps(conn, 5_000)

      Sqlite3.close(conn)
    end

    test "closed connection returns connection_closed" do
      {:ok, conn} = Sqlite3.open(":memory:")
      :ok = Sqlite3.close(conn)

      assert {:error, :connection_closed} =
               Sqlite3.set_progress_handler_steps(conn, 5_000)
    end

    test "concurrent close and set_progress_handler_steps does not segfault" do
      for steps <- [-1, 1, 1_000, 50_000], _ <- 1..100 do
        {:ok, conn} = Sqlite3.open(":memory:")
        parent = self()

        spawn(fn -> send(parent, {:close, Sqlite3.close(conn)}) end)

        spawn(fn ->
          send(
            parent,
            {:progress_steps, Sqlite3.set_progress_handler_steps(conn, steps)}
          )
        end)

        assert_receive {:close, :ok}, 1000

        assert_receive {:progress_steps, result}, 1000
        assert result in [:ok, {:error, :connection_closed}]
      end
    end
  end

  # -- New NIF: cancel/1 -------------------------------------------------------

  describe ".cancel/1" do
    test "returns :ok on an idle connection" do
      {:ok, conn} = Sqlite3.open(":memory:")

      assert :ok = Sqlite3.cancel(conn)

      Sqlite3.close(conn)
    end

    test "breaks through busy handler sleep" do
      with_file_db(fn path ->
        {:ok, db1} = Sqlite3.open(path)
        {:ok, db2} = Sqlite3.open(path)

        :ok = Sqlite3.execute(db1, "PRAGMA journal_mode=WAL")
        :ok = Sqlite3.execute(db1, "CREATE TABLE t (i INTEGER)")
        :ok = Sqlite3.execute(db1, "INSERT INTO t VALUES(1)")

        # db2 gets a long busy timeout — without cancel, it would wait 60s
        :ok = Sqlite3.set_busy_timeout(db2, 60_000)
        :ok = Sqlite3.set_progress_handler_steps(db2, -1)

        # db1 holds exclusive lock
        :ok = Sqlite3.execute(db1, "BEGIN IMMEDIATE")
        :ok = Sqlite3.execute(db1, "INSERT INTO t VALUES(2)")

        parent = self()

        # db2 tries to write — enters busy handler sleep
        spawn(fn ->
          result = Sqlite3.execute(db2, "INSERT INTO t VALUES(3)")
          send(parent, {:write_result, result})
        end)

        # Give it time to enter the busy handler
        Process.sleep(200)

        # Cancel should wake the busy handler immediately
        :ok = Sqlite3.cancel(db2)

        result =
          receive do
            {:write_result, r} -> r
          after
            2_000 -> :timeout
          end

        assert result != :timeout,
               "cancel did not break through busy handler within 2s"

        assert {:error, _} = result

        :ok = Sqlite3.execute(db1, "ROLLBACK")
        Sqlite3.close(db1)
        Sqlite3.close(db2)
      end)
    end

    test "cancelled connection can be reused after reset" do
      with_file_db(fn path ->
        {:ok, db1} = Sqlite3.open(path)
        {:ok, db2} = Sqlite3.open(path)

        :ok = Sqlite3.execute(db1, "PRAGMA journal_mode=WAL")
        :ok = Sqlite3.execute(db1, "CREATE TABLE t (i INTEGER)")
        :ok = Sqlite3.execute(db1, "INSERT INTO t VALUES(1)")

        :ok = Sqlite3.set_busy_timeout(db2, 60_000)

        :ok = Sqlite3.execute(db1, "BEGIN IMMEDIATE")
        :ok = Sqlite3.execute(db1, "INSERT INTO t VALUES(2)")

        parent = self()

        spawn(fn ->
          result = Sqlite3.execute(db2, "INSERT INTO t VALUES(3)")
          send(parent, {:write_result, result})
        end)

        Process.sleep(200)
        :ok = Sqlite3.cancel(db2)

        receive do
          {:write_result, _} -> :ok
        after
          2_000 -> flunk("cancel did not break through busy handler")
        end

        # Release the lock
        :ok = Sqlite3.execute(db1, "ROLLBACK")

        # db2 should be usable again for reads and writes
        assert {:ok, _stmt} = Sqlite3.prepare(db2, "SELECT * FROM t")
        assert :ok = Sqlite3.execute(db2, "INSERT INTO t VALUES(99)")

        Sqlite3.close(db1)
        Sqlite3.close(db2)
      end)
    end

    test "cancel on closed connection is a no-op" do
      {:ok, conn} = Sqlite3.open(":memory:")
      :ok = Sqlite3.close(conn)

      # cancel on a closed connection is safe (same as interrupt)
      assert :ok = Sqlite3.cancel(conn)
    end
  end

  describe "statement cleanup while another connection is busy" do
    test "dropping a statement does not block on the owning connection's busy handler" do
      path = Temp.path!()

      try do
        {:ok, holder} = Sqlite3.open(path)
        {:ok, waiter} = Sqlite3.open(path)

        :ok = Sqlite3.execute(holder, "PRAGMA journal_mode=WAL")
        :ok = Sqlite3.execute(holder, "CREATE TABLE t (id INTEGER PRIMARY KEY)")
        :ok = Sqlite3.set_busy_timeout(waiter, 3_000)

        parent = self()

        owner =
          spawn(fn ->
            {:ok, stmt} = Sqlite3.prepare(waiter, "SELECT 1")
            send(parent, :prepared)

            receive do
              :drop -> :ok
            end

            # Exit drops the last reference. The destructor must not wait out
            # waiter's busy_timeout.
            _ = stmt
          end)

        assert_receive :prepared, 1_000

        :ok = Sqlite3.execute(holder, "BEGIN IMMEDIATE")

        waiter_pid =
          spawn(fn ->
            result = Sqlite3.execute(waiter, "BEGIN IMMEDIATE")
            send(parent, {:waiter, result})
          end)

        assert await_busy(waiter_pid) == :blocked

        drop_ref = Process.monitor(owner)
        started = System.monotonic_time(:millisecond)
        send(owner, :drop)

        assert_receive {:DOWN, ^drop_ref, :process, ^owner, reason}, 8_000
        drop_ms = System.monotonic_time(:millisecond) - started

        assert reason == :normal
        assert drop_ms < 500, "statement cleanup blocked for #{drop_ms}ms"

        :ok = Sqlite3.execute(holder, "COMMIT")

        assert_receive {:waiter, :ok}, 2_000

        assert :ok = Sqlite3.execute(waiter, "SELECT 1")
        assert :ok = Sqlite3.close(waiter)
        assert :ok = Sqlite3.close(holder)
      after
        File.rm(path)
        File.rm(path <> "-wal")
        File.rm(path <> "-shm")
      end
    end

    test "releasing a statement does not block on the owning connection's busy handler" do
      path = Temp.path!()

      try do
        {:ok, holder} = Sqlite3.open(path)
        {:ok, waiter} = Sqlite3.open(path)

        :ok = Sqlite3.execute(holder, "PRAGMA journal_mode=WAL")
        :ok = Sqlite3.execute(holder, "CREATE TABLE t (id INTEGER PRIMARY KEY)")
        :ok = Sqlite3.set_busy_timeout(waiter, 3_000)

        # Prepared on the waiter, released from the lock holder. The connection
        # argument must not choose a different mutex.
        {:ok, stmt} = Sqlite3.prepare(waiter, "SELECT 1")

        :ok = Sqlite3.execute(holder, "BEGIN IMMEDIATE")

        parent = self()

        waiter_pid =
          spawn(fn ->
            result = Sqlite3.execute(waiter, "BEGIN IMMEDIATE")
            send(parent, {:waiter, result})
          end)

        assert await_busy(waiter_pid) == :blocked

        started = System.monotonic_time(:millisecond)
        assert :ok = Sqlite3.release(holder, stmt)
        release_ms = System.monotonic_time(:millisecond) - started

        assert release_ms < 500, "statement release blocked for #{release_ms}ms"

        :ok = Sqlite3.execute(holder, "COMMIT")

        assert_receive {:waiter, :ok}, 2_000

        assert :ok = Sqlite3.execute(waiter, "SELECT 1")
        assert :ok = Sqlite3.close(waiter)
        assert :ok = Sqlite3.close(holder)
      after
        File.rm(path)
        File.rm(path <> "-wal")
        File.rm(path <> "-shm")
      end
    end

    test "a statement dropped during a busy call does not keep a WAL read mark" do
      path = Temp.path!()
      parent = self()
      {:ok, holder} = Sqlite3.open(path)
      {:ok, waiter} = Sqlite3.open(path)

      # Interrupt before close, then delete. Deleting while the query still
      # has the file open logs SQLITE_WARNING and fails later log-hook tests.
      on_exit(fn ->
        Sqlite3.interrupt(waiter)
        Sqlite3.close(waiter)
        Sqlite3.close(holder)
        File.rm(path)
        File.rm(path <> "-wal")
        File.rm(path <> "-shm")
      end)

      :ok = Sqlite3.execute(holder, "PRAGMA journal_mode=WAL")
      :ok = Sqlite3.execute(holder, "CREATE TABLE t (id INTEGER PRIMARY KEY)")
      :ok = Sqlite3.execute(holder, "INSERT INTO t VALUES (1)")

      reader =
        spawn(fn ->
          {:ok, stmt} = Sqlite3.prepare(waiter, "SELECT id FROM t")
          {:row, [1]} = Sqlite3.step(waiter, stmt)
          send(parent, :stepped)

          receive do
            :drop -> :ok
          end

          _ = stmt
        end)

      assert_receive :stepped, 1_000

      # A write upgrade of this open read returns SQLITE_BUSY_SNAPSHOT and
      # does not enter the busy handler. Hold the connection mutex with a
      # query that runs until interrupted, so the dropped statement has to
      # be queued. A fixed iteration count finishes too soon on a fast
      # machine and too late on CI.
      waiter_pid =
        spawn(fn ->
          result =
            Sqlite3.execute(
              waiter,
              "WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c LIMIT 1000000000) SELECT max(x) FROM c"
            )

          send(parent, {:waiter, result})
        end)

      assert await_busy(waiter_pid) == :blocked

      drop_ref = Process.monitor(reader)
      send(reader, :drop)
      assert_receive {:DOWN, ^drop_ref, :process, ^reader, :normal}, 1_000

      # Ending the call releases the connection mutex and drains the queued
      # finalize. Waiting for the query to finish on its own is not bounded.
      :ok = Sqlite3.interrupt(waiter)
      assert_receive {:waiter, {:error, "interrupted"}}, 2_000

      # No further call on waiter. Finalize has to have run when the long
      # read released the connection mutex. RESTART, unlike PASSIVE, returns
      # SQLITE_BUSY while any reader still holds a WAL read mark.
      :ok = Sqlite3.set_busy_timeout(holder, 0)
      {:ok, checkpoint} = Sqlite3.prepare(holder, "PRAGMA wal_checkpoint(RESTART)")
      assert {:row, [0, _, _]} = Sqlite3.step(holder, checkpoint)
      :ok = Sqlite3.release(holder, checkpoint)

      assert :ok = Sqlite3.close(waiter)
      assert :ok = Sqlite3.close(holder)
    end
  end

  # Match the syntax-error log and ignore other SQLITE notices. The hook
  # is process-global, so a blanket refute_receive fails when another
  # connection logs while this test is running.
  defp assert_syntax_error_log(sql) do
    msg = "near \"some\": syntax error in \"" <> sql <> "\""
    assert_receive {:log, 1, ^msg}, 1_000
    refute_receive {:log, 1, ^msg}, 100
  end

  defp await_busy(pid) do
    deadline = System.monotonic_time(:millisecond) + 2_000
    stream = Stream.repeatedly(fn -> poll_busy(pid, deadline) end)
    Enum.find(stream, &(&1 != :retry))
  end

  defp poll_busy(pid, deadline) do
    Process.sleep(20)

    cond do
      System.monotonic_time(:millisecond) > deadline ->
        :timeout

      waiter_finished?() ->
        :finished

      waiter_blocked?(pid) ->
        :blocked

      true ->
        :retry
    end
  end

  defp waiter_blocked?(pid) do
    Process.info(pid, :status) == {:status, :running} and still_blocked?(pid)
  end

  defp still_blocked?(pid) do
    Process.sleep(150)

    Process.info(pid, :status) == {:status, :running} and not waiter_finished?()
  end

  defp waiter_finished? do
    {:messages, messages} = Process.info(self(), :messages)
    Enum.any?(messages, &match?({:waiter, _}, &1))
  end
end
