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
  failed_commit { listing.save }.message.should eq(error.message)

  content_of(model.find!(listing.id).cover).should eq("replacement")
  permanent_contents.should eq(["original", "replacement"])
  listing.cover.try(&.storage_name).should eq("temporary")
  content_of(listing.cover).should eq("replacement")
end

private def stored_destroy_deletes_no_file(model : T.class, error : Exception) : Nil forall T
  listing = saved_listing(model)
  NextCommit.error_after_it_is_stored = error
  failed_commit { listing.destroy }.message.should eq(error.message)

  model.find(listing.id).should be_nil
  permanent_contents.should eq(["original"])
end

# *refusal* makes the database refuse the next COMMIT.
private def refused_commit_loses_nothing(model : T.class, refusal : DB::Connection -> Nil, message : Regex) : Nil forall T
  listing = saved_listing(model)
  listing.cover = IO::Memory.new("replacement")
  NextCommit.before_it_is_sent = refusal
  failed_commit { listing.save }.message.to_s.should match(message)

  content_of(model.find!(listing.id).cover).should eq("original")
  # Every failed COMMIT keeps the copy, a refused one as well.
  permanent_contents.should eq(["original", "replacement"])
  content_of(listing.cover).should eq("replacement")
end

private def refused_destroy_deletes_no_file(model : T.class, refusal : DB::Connection -> Nil, message : Regex) : Nil forall T
  listing = saved_listing(model)
  NextCommit.before_it_is_sent = refusal
  failed_commit { listing.destroy }.message.to_s.should match(message)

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

private macro examples_for_a_failed_commit(model, refusal, message)
  it "keeps the file when waiting for the answer to COMMIT times out" do
    stored_replacement_is_kept({{ model }}, DB::Error.new("timed out waiting for COMMIT"))
  end

  it "keeps the file when the client fails after the row is stored" do
    stored_replacement_is_kept({{ model }}, ArgumentError.new("could not read the answer"))
  end

  it "keeps both files when the database refuses the COMMIT" do
    refused_commit_loses_nothing({{ model }}, {{ refusal }}, {{ message }})
  end

  it "deletes no file when the answer to a destroy's COMMIT is missing" do
    stored_destroy_deletes_no_file({{ model }}, DB::Error.new("timed out waiting for COMMIT"))
    reset_storages
    stored_destroy_deletes_no_file({{ model }}, ArgumentError.new("could not read the answer"))
  end

  it "deletes no file when the database refuses a destroy's COMMIT" do
    refused_destroy_deletes_no_file({{ model }}, {{ refusal }}, {{ message }})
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
      leave_a_reference_open,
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
        leave_a_reference_open,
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
          other.unprepared.exec("SET GLOBAL super_read_only = ON")
          other.close
        end,
        /read-only/)
    end
  {% end %}
end
