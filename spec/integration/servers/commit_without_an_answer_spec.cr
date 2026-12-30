# A COMMIT that fails while its connection stays open. Whether the row is stored
# stays unknown to the program, so every file stays.
require "./databases"

private def failed_commit(& : -> _) : Exception
  yield
  raise "Expected the COMMIT to fail"
rescue error
  connection = NextCommit.connection || raise "Expected a COMMIT, got #{error.message}"
  connection.closed?.should be_false
  error
ensure
  NextCommit.connection = nil
end

private def permanent_contents : Array(String)
  memory_storage("permanent").contents_by_storage_location.values.map { |bytes| String.new(bytes) }.sort!
end

# The database stores the row, and then *error* takes the place of its answer.
private def stored_replacement_is_kept(model : T.class, error : Exception) : Nil forall T
  listing = saved_listing(model)
  listing.cover = IO::Memory.new("replacement")
  NextCommit.error_after_it_is_stored = error
  raised = failed_commit { listing.save }
  raised.class.should eq(error.class)
  raised.message.should eq(error.message)

  content_of(model.find!(listing.id).cover).should eq("replacement")
  permanent_contents.should eq(["original", "replacement"])
  listing.cover.try(&.storage_name).should eq("temporary")
  content_of(listing.cover).should eq("replacement")
end

private def stored_destroy_deletes_no_file(model : T.class, error : Exception) : Nil forall T
  listing = saved_listing(model)
  NextCommit.error_after_it_is_stored = error
  raised = failed_commit { listing.destroy }
  raised.class.should eq(error.class)
  raised.message.should eq(error.message)

  model.find(listing.id).should be_nil
  permanent_contents.should eq(["original"])
end

# *refusal* makes the database refuse the next COMMIT.
private def refused_commit_loses_nothing(model : T.class, refusal : DB::Connection -> Nil, error_class : Grant::StatementInvalid.class, message : Regex) : Nil forall T
  listing = saved_listing(model)
  listing.cover = IO::Memory.new("replacement")
  NextCommit.before_it_is_sent = refusal
  raised = failed_commit { listing.save }
  raised.class.should eq(error_class)
  raised.message.to_s.should match(message)

  content_of(model.find!(listing.id).cover).should eq("original")
  # Every failed COMMIT keeps the copy, a refused one as well.
  permanent_contents.should eq(["original", "replacement"])
  content_of(listing.cover).should eq("replacement")
end

private def refused_destroy_deletes_no_file(model : T.class, refusal : DB::Connection -> Nil, error_class : Grant::StatementInvalid.class, message : Regex) : Nil forall T
  listing = saved_listing(model)
  NextCommit.before_it_is_sent = refusal
  raised = failed_commit { listing.destroy }
  raised.class.should eq(error_class)
  raised.message.to_s.should match(message)

  content_of(model.find!(listing.id).cover).should eq("original")
  permanent_contents.should eq(["original"])
end

# A row that names nothing, which the database notices at COMMIT.
private def leave_a_reference_open : DB::Connection -> Nil
  Proc(DB::Connection, Nil).new do |connection|
    connection.exec("INSERT INTO deferred_references VALUES (-1)")
    nil
  end
end

private macro examples_for_a_failed_commit(model, refusal, error_class, message)
  it "keeps the file when waiting for the answer to COMMIT times out" do
    stored_replacement_is_kept({{ model }}, DB::Error.new("timed out waiting for COMMIT"))
  end

  it "keeps the file when the client fails after the row is stored" do
    stored_replacement_is_kept({{ model }}, ArgumentError.new("could not read the answer"))
  end

  it "keeps both files when the database refuses the COMMIT" do
    refused_commit_loses_nothing({{ model }}, {{ refusal }}, {{ error_class }}, {{ message }})
  end

  it "deletes no file when the answer to a destroy's COMMIT is missing" do
    stored_destroy_deletes_no_file({{ model }}, DB::Error.new("timed out waiting for COMMIT"))
    reset_storages
    stored_destroy_deletes_no_file({{ model }}, ArgumentError.new("could not read the answer"))
  end

  it "deletes no file when the database refuses a destroy's COMMIT" do
    refused_destroy_deletes_no_file({{ model }}, {{ refusal }}, {{ error_class }}, {{ message }})
  end
end

describe "a COMMIT that fails while its connection stays open" do
  before_each { reset_storages }

  describe "on SQLite" do
    before_all do
      make_table(LocalFileListing, "id INTEGER PRIMARY KEY, title TEXT, cover_data TEXT")
      LocalFileListing.adapter.open do |connection|
        connection.exec "DROP TABLE IF EXISTS deferred_references"
        connection.exec "CREATE TABLE deferred_references (id INTEGER REFERENCES local_file_listings(id) DEFERRABLE INITIALLY DEFERRED)"
      end
    end

    examples_for_a_failed_commit(LocalFileListing,
      leave_a_reference_open, Grant::InvalidForeignKey,
      /FOREIGN KEY constraint failed/)
  end

  {% if env("GEMMA_PG_URL") %}
    describe "on PostgreSQL" do
      before_all do
        PostgresListing.adapter.open(&.exec("DROP TABLE IF EXISTS deferred_references"))
        make_table(PostgresListing, "id BIGSERIAL PRIMARY KEY, title TEXT, cover_data TEXT")
        PostgresListing.adapter.open(&.exec("CREATE TABLE deferred_references (id BIGINT REFERENCES postgres_listings(id) DEFERRABLE INITIALLY DEFERRED)"))
      end

      after_all { PostgresListing.adapter.open(&.exec("DROP TABLE IF EXISTS deferred_references")) }

      examples_for_a_failed_commit(PostgresListing,
        leave_a_reference_open, Grant::InvalidForeignKey,
        /violates foreign key constraint/)
    end
  {% end %}

  {% if env("GEMMA_MYSQL_URL") %}
    describe "on MySQL" do
      before_all { make_table(MysqlListing, "id BIGINT AUTO_INCREMENT PRIMARY KEY, title TEXT, cover_data TEXT") }
      after_each { MysqlListing.adapter.open(&.exec("SET GLOBAL read_only = OFF")) }

      # MySQL has no deferred constraints. It refuses the COMMIT of a write once
      # another connection has made the server read-only.
      examples_for_a_failed_commit(MysqlListing,
        Proc(DB::Connection, Nil).new do |_connection|
          other = DB.connect(MYSQL_URI.to_s)
          begin
            other.unprepared.exec("SET GLOBAL super_read_only = ON")
          ensure
            other.close
          end
        end,
        Grant::StatementInvalid, /Error 1290: .*read-only/)
    end
  {% end %}
end

Grant::Connections << Grant::Adapter::Sqlite.new(name: "other_file", url: "sqlite3::memory:")
define_listings("OtherFile", other_file)

# The COMMIT runs in Grant's ensure after the return.
private def save_before_return(listing : T) : Nil forall T
  T.transaction do
    listing.save!
    return
  end
end

private def check_nested_commits(outer : T.class, inner : U.class) : Nil forall T, U
  first = saved_listing(outer)
  second = saved_listing(inner)
  first.cover = IO::Memory.new("outer")
  second.cover = IO::Memory.new("inner")
  expect_raises(DB::Error, "outer answer lost") do
    outer.transaction do
      first.save!
      NextCommit.error_after_it_is_stored = DB::Error.new("inner answer lost")
      expect_raises(DB::Error, "inner answer lost") { save_before_return(second) }
      if outer.adapter.mysql?
        outer.adapter.open(&.unprepared.exec("RELEASE SAVEPOINT gemma_beginning"))
      end
      NextCommit.error_after_it_is_stored = DB::Error.new("outer answer lost")
    end
  end
  content_of(inner.find!(second.id).cover).should eq("inner")
  content_of(outer.find!(first.id).cover).should eq("outer")
ensure
  NextCommit.connection = nil
  NextCommit.error_after_it_is_stored = nil
end

describe "nested transactions with attachments" do
  before_each do
    reset_storages
    make_table(LocalFileListing, "id INTEGER PRIMARY KEY, title TEXT, cover_data TEXT")
    make_table(OtherFileListing, "id INTEGER PRIMARY KEY, title TEXT, cover_data TEXT")
  end

  it "keeps both stored files after a failed inner COMMIT on return and a lost outer answer" do
    check_nested_commits(LocalFileListing, OtherFileListing)
    permanent_contents.should eq(["inner", "original", "original", "outer"])
  end

  {% if env("GEMMA_MYSQL_URL") %}
    context "with MySQL" do
      before_each { make_table(MysqlListing, "id BIGINT AUTO_INCREMENT PRIMARY KEY, title TEXT, cover_data TEXT") }

      it "keeps the outer MySQL savepoint until the outer transaction ends" do
        check_nested_commits(MysqlListing, LocalFileListing)
        permanent_contents.should eq(["inner", "original", "original", "outer"])
      end

      it "keeps both stored files when MySQL commits on return" do
        check_nested_commits(LocalFileListing, MysqlListing)
        permanent_contents.should eq(["inner", "original", "original", "outer"])
      end
    end
  {% end %}

  it "undoes only the inner file when the inner block raises" do
    first = saved_listing(LocalFileListing)
    second = saved_listing(OtherFileListing)
    LocalFileListing.transaction do
      first.cover = IO::Memory.new("outer")
      first.save!
      expect_raises(ArgumentError, "stop inner") do
        OtherFileListing.transaction do
          second.cover = IO::Memory.new("inner")
          second.save!
          raise ArgumentError.new("stop inner")
        end
      end
      permanent_contents.should eq(["original", "original", "outer"])
      content_of(second.cover).should eq("inner")
      second.cover.try(&.storage_name).should eq("temporary")
    end
    content_of(LocalFileListing.find!(first.id).cover).should eq("outer")
    content_of(OtherFileListing.find!(second.id).cover).should eq("original")
    second.save!
    permanent_contents.should eq(["inner", "outer"])
  end

  it "keeps a successful return on another database across the outer rollback" do
    first = saved_listing(LocalFileListing)
    second = saved_listing(OtherFileListing)
    LocalFileListing.transaction do
      first.cover = IO::Memory.new("outer")
      first.save!
      second.cover = IO::Memory.new("inner")
      save_before_return(second)
      raise Grant::Transaction::Rollback.new
    end
    content_of(LocalFileListing.find!(first.id).cover).should eq("original")
    content_of(OtherFileListing.find!(second.id).cover).should eq("inner")
    permanent_contents.should_not contain("outer")
    content_of(first.cover).should eq("outer")
  end

  it "keeps a joined save after a handled raise and a lost answer on the same database" do
    listing = saved_listing(LocalFileListing)
    expect_raises(DB::Error, "answer lost") do
      LocalFileListing.transaction do
        expect_raises(ArgumentError, "joined") do
          LocalFileListing.transaction do
            listing.cover = IO::Memory.new("joined")
            listing.save!
            raise ArgumentError.new("joined")
          end
        end
        NextCommit.error_after_it_is_stored = DB::Error.new("answer lost")
      end
    end
    content_of(LocalFileListing.find!(listing.id).cover).should eq("joined")
  ensure
    NextCommit.connection = nil
    NextCommit.error_after_it_is_stored = nil
  end

  it "restores a reload on the database that rolls back after the other commits" do
    listing = saved_listing(LocalFileListing)
    reader = LocalFileListing.find!(listing.id)
    LocalFileListing.transaction(joinable: false) do
      OtherFileListing.transaction do
        listing.cover = IO::Memory.new("outer")
        listing.save!
        content_of(reader.reload.cover).should eq("outer")
      end
      content_of(reader.cover).should eq("outer")
      raise Grant::Transaction::Rollback.new
    end
    content_of(reader.cover).should eq("original")
    permanent_contents.should eq(["original"])
    content_of(listing.cover).should eq("outer")
  end

  it "keeps a reload of a committed row when only another database rolls back" do
    listing = saved_listing(LocalFileListing)
    reader = LocalFileListing.find!(listing.id)
    OtherFileListing.transaction do
      listing.cover = IO::Memory.new("stored")
      listing.save!
      content_of(reader.reload.cover).should eq("stored")
      raise Grant::Transaction::Rollback.new
    end
    content_of(reader.cover).should eq("stored")
    content_of(LocalFileListing.find!(listing.id).cover).should eq("stored")
  end

  it "waits for the owning database when deleting through another database's block" do
    first = saved_listing(LocalFileListing)
    second = saved_listing(LocalFileListing)
    LocalFileListing.transaction(joinable: false) do
      OtherFileListing.transaction do
        first.destroy.should be_true
        second.delete
      end
      permanent_contents.should eq(["original", "original"])
      raise Grant::Transaction::Rollback.new
    end
    first.destroyed?.should be_false
    second.destroyed?.should be_false
    content_of(LocalFileListing.find!(first.id).cover).should eq("original")
    content_of(LocalFileListing.find!(second.id).cover).should eq("original")
  end
end
