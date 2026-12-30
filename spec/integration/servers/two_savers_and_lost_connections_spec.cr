require "./support"

# The same saves on every database Grant supports. SQLite always runs. The
# servers are compiled in when their address is set:
#
#   GEMMA_PG_URL=postgres://gemma@127.0.0.1:5432/gemma \
#   GEMMA_MYSQL_URL="mysql://root:gemma-spec@127.0.0.1:3306/gemma" \
#     crystal-alpha spec spec/integration/servers
#
# The MySQL user has to read performance_schema.data_lock_waits.
SERVER_SPEC_DATABASE_PATH = ENV["GEMMA_STOPPED_SAVE_SQLITE"]? || File.join(Dir.tempdir, "gemma-servers-#{Process.pid}.db")
Grant::Connections << Grant::Adapter::Sqlite.new(name: "local_file", url: "sqlite3:#{SERVER_SPEC_DATABASE_PATH}")
define_listings("LocalFile", local_file)
SaveInAnotherProgram.perform(LocalFileListing) if ENV[SaveInAnotherProgram::DATABASE]? == "local_file"

{% if env("GEMMA_PG_URL") %}
  require "grant/adapter/pg"

  POSTGRES_URI   = URI.parse(ENV["GEMMA_PG_URL"])
  POSTGRES_PROXY = CommitProxy.new(POSTGRES_URI.host || "127.0.0.1", (POSTGRES_URI.port || 5432).to_u16)
  Grant::Connections << Grant::Adapter::Pg.new(name: "postgres", url: POSTGRES_URI.to_s)
  # Without prepared statements each COMMIT passes the proxy as text.
  Grant::Connections << Grant::Adapter::Pg.new(name: "postgres_lossy", url: address_through_proxy(POSTGRES_URI, POSTGRES_PROXY, "sslmode=disable&prepared_statements=false"))
  define_listings("Postgres", postgres)
  SaveInAnotherProgram.perform(PostgresListing) if ENV[SaveInAnotherProgram::DATABASE]? == "postgres"
  define_listings("LossyPostgres", postgres_lossy, postgres)
{% end %}

{% if env("GEMMA_MYSQL_URL") %}
  require "grant/adapter/mysql"

  MYSQL_URI   = URI.parse(ENV["GEMMA_MYSQL_URL"])
  MYSQL_PROXY = CommitProxy.new(MYSQL_URI.host || "127.0.0.1", (MYSQL_URI.port || 3306).to_u16)
  Grant::Connections << Grant::Adapter::Mysql.new(name: "mysql", url: MYSQL_URI.to_s)
  Grant::Connections << Grant::Adapter::Mysql.new(name: "mysql_lossy", url: address_through_proxy(MYSQL_URI, MYSQL_PROXY, "ssl-mode=disabled"))
  define_listings("Mysql", mysql)
  SaveInAnotherProgram.perform(MysqlListing) if ENV[SaveInAnotherProgram::DATABASE]? == "mysql"
  define_listings("LossyMysql", mysql_lossy, mysql)
{% end %}

private def address_through_proxy(address : URI, proxy : CommitProxy, options : String) : String
  through_proxy = address.dup
  through_proxy.host = "127.0.0.1"
  through_proxy.port = proxy.port.to_i32
  through_proxy.query = options
  through_proxy.to_s
end

private CONFLICT = "was changed by someone else; reload and try again"

private def make_table(model : Grant::Base.class, columns : String) : Nil
  model.adapter.open do |connection|
    connection.exec "DROP TABLE IF EXISTS #{model.table_name}"
    connection.exec "CREATE TABLE #{model.table_name} (#{columns})"
  end
end

private def content_of(file : Gemma::StoredFile?) : String
  file && file.exists_in_storage? ? file.open_for_reading(&.gets_to_end) : "(missing)"
end

private def saved_listing(model : T.class) : T forall T
  listing = model.new(title: "first")
  listing.cover = IO::Memory.new("original")
  listing.save!
  listing
end

private def pausing_storage : PausingStorage
  storage = PausingStorage.new
  Gemma.configure(&.permanent_storage = storage)
  storage
end

# Runs the block in a fiber of its own, and so on a connection of its own.
private def in_another_fiber(finished : Channel(Bool | Exception) = Channel(Bool | Exception).new(1), &block : -> Bool) : Channel(Bool | Exception)
  spawn do
    finished.send(block.call)
  rescue error
    finished.send(error)
  end
  finished
end

private def answer_of(finished : Channel(Bool | Exception)) : Bool
  select
  when answer = finished.receive
    raise answer if answer.is_a?(Exception)
    answer
  when timeout(20.seconds)
    raise "Expected the other saver to finish"
  end
end

# Asks the server until it reports that a statement waits for a lock.
private def wait_for_a_blocked_statement(model : Grant::Base.class, query : String) : Nil
  deadline = Time.instant + 20.seconds
  loop do
    waiting = model.adapter.open(&.scalar(query)).as(Int).to_i64
    return if waiting > 0
    raise "Expected the second saver to wait for the row" if Time.instant > deadline
    Fiber.yield
  end
end

private def second_saver_waits_for_the_first(model : T.class, waiting_query : String) : Nil forall T
  storage = pausing_storage
  listing = saved_listing(model)
  first = model.find!(listing.id)
  second = model.find!(listing.id)
  first.cover = IO::Memory.new("from the first")
  second.cover = IO::Memory.new("from the second")
  second_answer = Channel(Bool | Exception).new(1)
  storage.before_next_write = -> do
    in_another_fiber(second_answer) { second.save }
    wait_for_a_blocked_statement(model, waiting_query)
  end

  first.save.should be_true
  answer_of(second_answer).should be_false
  second.errors[:cover].should eq([CONFLICT])
  second.cover.try(&.storage_name).should eq("temporary")
  content_of(second.cover).should eq("from the second")
  content_of(model.find!(listing.id).cover).should eq("from the first")
  storage.contents_by_storage_location.size.should eq(1)
end

# The first saver's transaction has already read the row when the other saves.
# SQLite has no lock for one row: it refuses the write itself, and the next try
# compares with the new row.
private def older_snapshot_is_refused(model : T.class) : Nil forall T
  storage = pausing_storage
  listing = saved_listing(model)
  stale = nil
  saved = nil
  model.transaction do
    record = stale = model.find!(listing.id)
    answer_of(in_another_fiber do
      other = model.find!(listing.id)
      other.cover = IO::Memory.new("from the other")
      other.save!
      true
    end)
    record.cover = IO::Memory.new("from the stale one")
    saved = record.save
  end
  saved.should be_false
  record = stale || raise "Expected a loaded record"
  if model.adapter.sqlite?
    record.errors[:base].should eq(["database is locked"])
    record.save.should be_false
  end
  record.errors[:cover].should eq([CONFLICT])
  content_of(record.cover).should eq("from the stale one")
  content_of(model.find!(listing.id).cover).should eq("from the other")
  storage.contents_by_storage_location.size.should eq(1)
end

private def every_column_save_is_refused(model : T.class) : Nil forall T
  pausing_storage
  listing = saved_listing(model)
  stale = model.find!(listing.id)
  other = model.find!(listing.id)
  other.cover = IO::Memory.new("from the other")
  other.save!
  stale.title = "renamed"

  saved = stale.save
  row = model.find!(listing.id)
  content_of(row.cover).should eq("from the other")
  saved.should be_false
  stale.errors[:cover].should eq([CONFLICT])
  row.title.should eq("first")
end

private def lost_answer_keeps_the_file(lossy_model : T.class, model : U.class, proxy : CommitProxy) : Nil forall T, U
  storage = pausing_storage
  listing = saved_listing(model)
  record = lossy_model.find!(listing.id)
  record.cover = IO::Memory.new("replacement")
  proxy.next_loss = :answer
  expect_raises(Grant::ConnectionFailed, /\ACould not connect to the database\z/) { record.save }
  proxy.next_loss.none?.should be_true

  content_of(model.find!(listing.id).cover).should eq("replacement")
  storage.contents_by_storage_location.size.should eq(2)
  record.cover.try(&.storage_name).should eq("temporary")
  record.save.should be_false
  record.errors[:cover].should eq([CONFLICT])
end

private def lost_commit_can_be_tried_again(lossy_model : T.class, model : U.class, proxy : CommitProxy) : Nil forall T, U
  storage = pausing_storage
  listing = saved_listing(model)
  record = lossy_model.find!(listing.id)
  record.cover = IO::Memory.new("replacement")
  proxy.next_loss = :commit
  expect_raises(Grant::ConnectionFailed, /\ACould not connect to the database\z/) { record.save }
  content_of(model.find!(listing.id).cover).should eq("original")

  record.save.should be_true
  content_of(model.find!(listing.id).cover).should eq("replacement")
  # The first try left a copy behind: nothing said whether its row was stored.
  storage.contents_by_storage_location.size.should eq(2)
end

# *step* is the last thing the program does before its KILL.
private def killed_save(model : T.class, database : String, step : String) : FoundAfterStop forall T
  with_file_system_storages do |folder|
    listing = saved_listing(model)
    id = listing.id || raise "Expected a saved listing"
    SaveInAnotherProgram.run_until_stop(step, database, id, folder).should eq(step)
    FoundAfterStop.from_json(SaveInAnotherProgram.run_until_stop("look", database, id, folder))
  end
end

private macro examples_for_every_database(prefix, database)
  it "refuses a save whose transaction read the row before the other save" do
    older_snapshot_is_refused({{ prefix.id }}Listing)
  end

  it "refuses an every-column title save over a replaced file" do
    every_column_save_is_refused({{ prefix.id }}EveryColumnListing)
  end

  it "keeps the old file when the program is killed after the copy" do
    found = killed_save({{ prefix.id }}Listing, {{ database }}, "copied")
    found.cover.should eq("original")
    found.list_of_stored_files.should eq(["original", "replacement"])
  end

  it "keeps the new file when the program is killed after the commit" do
    found = killed_save({{ prefix.id }}Listing, {{ database }}, "committed")
    found.cover.should eq("replacement")
    found.list_of_stored_files.should eq(["original", "replacement"])
  end
end

private macro examples_for_a_server(prefix, proxy, waiting_query)
  it "lets the second saver wait for the first and then refuses it" do
    second_saver_waits_for_the_first({{ prefix.id }}Listing, {{ waiting_query }})
  end

  it "keeps the new file when the answer to COMMIT is lost" do
    lost_answer_keeps_the_file(Lossy{{ prefix.id }}Listing, {{ prefix.id }}Listing, {{ proxy }})
  end

  it "saves on the next try when the COMMIT never arrived" do
    lost_commit_can_be_tried_again(Lossy{{ prefix.id }}Listing, {{ prefix.id }}Listing, {{ proxy }})
  end
end

describe "two savers, lost connections and killed programs" do
  after_each { reset_storages }

  describe "on SQLite" do
    before_all do
      ENV["GEMMA_STOPPED_SAVE_SQLITE"] = SERVER_SPEC_DATABASE_PATH
      make_table(LocalFileListing, "id INTEGER PRIMARY KEY, title TEXT, cover_data TEXT")
    end

    after_all do
      ENV.delete("GEMMA_STOPPED_SAVE_SQLITE")
      {"", "-wal", "-shm"}.each { |suffix| File.delete?(SERVER_SPEC_DATABASE_PATH + suffix) }
    end

    examples_for_every_database("LocalFile", "local_file")

    it "stores one save whole when the other saver commits during the copy" do
      storage = pausing_storage
      listing = saved_listing(LocalFileListing)
      first = LocalFileListing.find!(listing.id)
      second = LocalFileListing.find!(listing.id)
      first.cover = IO::Memory.new("from the first")
      second.cover = IO::Memory.new("from the second")
      storage.before_next_write = -> do
        answer_of(in_another_fiber { second.save }).should be_true
        nil
      end

      first.save.should be_false
      first.errors[:base].should eq(["database is locked"])
      first.save.should be_false
      first.errors[:cover].should eq([CONFLICT])
      content_of(first.cover).should eq("from the first")
      content_of(LocalFileListing.find!(listing.id).cover).should eq("from the second")
      storage.contents_by_storage_location.size.should eq(1)
    end
  end

  {% if env("GEMMA_PG_URL") %}
    describe "on PostgreSQL" do
      before_all { make_table(PostgresListing, "id BIGSERIAL PRIMARY KEY, title TEXT, cover_data TEXT") }

      examples_for_every_database("Postgres", "postgres")
      examples_for_a_server("Postgres", POSTGRES_PROXY,
        "SELECT COUNT(*) FROM pg_stat_activity WHERE datname = current_database() AND wait_event_type = 'Lock'")
    end
  {% end %}

  {% if env("GEMMA_MYSQL_URL") %}
    describe "on MySQL" do
      before_all { make_table(MysqlListing, "id BIGINT AUTO_INCREMENT PRIMARY KEY, title TEXT, cover_data TEXT") }

      examples_for_every_database("Mysql", "mysql")
      examples_for_a_server("Mysql", MYSQL_PROXY, "SELECT COUNT(*) FROM performance_schema.data_lock_waits")
    end
  {% end %}
end
