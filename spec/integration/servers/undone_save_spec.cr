# What a save answers when it was undone, and what stays when MySQL commits a
# transaction early.
require "./databases"

class StopAfterTheRowIsWritten < Exception
end

# The first callback surrounds Gemma's and handles an error raised after the write.
private macro define_handled_listing(prefix, connection_name)
  class {{ prefix.id }}HandledListing < Grant::Base
    connection {{ connection_name }}
    table {{ connection_name.id }}_listings

    column id : Int64, primary: true
    column title : String?

    around_save :handle_the_error
    include Gemma::Grant::ModelWithAttachedFiles
    has_one_attached_file :cover
    after_save :stop_when_asked

    @[JSON::Field(ignore: true)]
    @[YAML::Field(ignore: true)]
    property error_after_the_write : Exception?

    private def handle_the_error(block : Proc(Nil)) : Nil
      block.call
    rescue StopAfterTheRowIsWritten
    end

    private def stop_when_asked : Nil
      if error = error_after_the_write
        raise error
      end
    end
  end
end

define_handled_listing("LocalFile", local_file)
{% if env("GEMMA_PG_URL") %} define_handled_listing("Postgres", postgres) {% end %}
{% if env("GEMMA_MYSQL_URL") %} define_handled_listing("Mysql", mysql) {% end %}

private UNDONE = "The record was not saved because an error stopped the save"

private def permanent_contents : Array(String)
  memory_storage("permanent").contents_by_storage_location.values.map { |bytes| String.new(bytes) }.sort!
end

private def edited_listing(model : T.class) : T forall T
  listing = saved_listing(model)
  listing.title = "second"
  listing.cover = IO::Memory.new("replacement")
  listing
end

private def undone_update_answers_false(model : T.class, error : Exception) : Nil forall T
  listing = edited_listing(model)
  listing.error_after_the_write = error

  listing.save.should be_false
  listing.errors.map(&.message).should eq([UNDONE])
  expect_raises(Grant::RecordNotSaved, UNDONE) { listing.save! }

  row = model.find!(listing.id)
  {row.title, content_of(row.cover)}.should eq({"first", "original"})
  permanent_contents.should eq(["original"])
  {listing.persisted?, listing.title, listing.changed?, listing.has_cover_changed?}.should eq({true, "second", true, true})
  content_of(listing.cover).should eq("replacement")
  listing.cover.try(&.storage_name).should eq("temporary")

  listing.error_after_the_write = nil
  listing.save.should be_true
  row = model.find!(listing.id)
  {row.title, content_of(row.cover)}.should eq({"second", "replacement"})
  permanent_contents.should eq(["replacement"])
end

private def undone_create_answers_false(model : T.class, error : Exception) : Nil forall T
  model.clear
  listing = model.new(title: "new")
  listing.cover = IO::Memory.new("upload")
  listing.error_after_the_write = error

  listing.save.should be_false
  listing.errors.map(&.message).should eq([UNDONE])
  expect_raises(Grant::RecordNotSaved, UNDONE) { listing.save! }

  model.count.to_i64.should eq(0)
  permanent_contents.should be_empty
  {listing.new_record?, listing.persisted?, listing.id}.should eq({true, false, nil})
  content_of(listing.cover).should eq("upload")

  listing.error_after_the_write = nil
  listing.save.should be_true
  content_of(model.find!(listing.id).cover).should eq("upload")
  permanent_contents.should eq(["upload"])
end

# No file changes, so the write has no savepoint of Gemma's and stands.
private def handled_title_save_is_stored(model : T.class) : Nil forall T
  listing = saved_listing(model)
  listing.title = "second"
  listing.error_after_the_write = StopAfterTheRowIsWritten.new

  listing.save.should be_true
  row = model.find!(listing.id)
  {row.title, content_of(row.cover)}.should eq({"second", "original"})
end

# Saves a file, changes a table in the same transaction, and raises *error*.
# With *in_savepoint* the save and the change sit in a savepoint of their own.
# Returns the record and the error that reached the caller.
private def raise_after_a_schema_change(model : T.class, error : Exception, *, in_savepoint : Bool = false) : {T, Exception?} forall T
  model.adapter.open(&.exec("DROP TABLE IF EXISTS changed_tables"))
  model.adapter.open(&.exec("CREATE TABLE changed_tables (id INTEGER)"))
  listing = edited_listing(model)
  save_and_change = Proc(Nil).new do
    listing.save!
    model.adapter.open(&.exec("ALTER TABLE changed_tables ADD COLUMN note INTEGER"))
    raise error
  end
  raised = nil
  begin
    model.transaction do
      in_savepoint ? model.transaction(requires_new: true) { save_and_change.call } : save_and_change.call
    end
  rescue exception
    raised = exception
  end
  {listing, raised}
ensure
  model.adapter.open(&.exec("DROP TABLE IF EXISTS changed_tables"))
end

private macro examples_for_an_undone_save(prefix)
  it "answers false for an update that a handled error undid" do
    undone_update_answers_false({{ prefix.id }}HandledListing, StopAfterTheRowIsWritten.new)
  end

  it "answers false for a new record that a handled error undid" do
    undone_create_answers_false({{ prefix.id }}HandledListing, StopAfterTheRowIsWritten.new)
  end

  it "answers false when a callback raises Rollback" do
    undone_update_answers_false({{ prefix.id }}HandledListing, Grant::Transaction::Rollback.new)
    reset_storages
    undone_create_answers_false({{ prefix.id }}HandledListing, Grant::Transaction::Rollback.new)
  end

  it "answers true for a title that stays stored after a handled error" do
    handled_title_save_is_stored({{ prefix.id }}HandledListing)
  end
end

# These databases undo a schema change with the rest of the transaction.
private macro examples_for_an_undone_schema_change(model)
  it "undoes the row and deletes the new file when the block raises after a schema change" do
    [StopAfterTheRowIsWritten.new("stop"), Grant::Transaction::Rollback.new].each do |error|
      reset_storages
      listing, raised = raise_after_a_schema_change({{ model }}, error)
      raised.should eq(error.is_a?(Grant::Transaction::Rollback) ? nil : error)
      content_of({{ model }}.find!(listing.id).cover).should eq("original")
      permanent_contents.should eq(["original"])
    end
  end
end

describe "a save that is undone" do
  before_each { reset_storages }

  describe "on SQLite" do
    before_all { make_table(LocalFileListing, "id INTEGER PRIMARY KEY, title TEXT, cover_data TEXT") }

    examples_for_an_undone_save("LocalFile")

    describe "#save" do
      it "stores the title and the file" do
        listing = edited_listing(LocalFileHandledListing)
        listing.save.should be_true
        row = LocalFileHandledListing.find!(listing.id)
        {row.title, content_of(row.cover)}.should eq({"second", "replacement"})
      end

      context "at the boundary, when a handled error follows a write without a file" do
        it "answers true, because the write stands" do
          listing = saved_listing(LocalFileHandledListing)
          listing.title = "second"
          listing.error_after_the_write = StopAfterTheRowIsWritten.new
          listing.save.should be_true
          listing.errors.should be_empty
        end
      end

      context "just past the boundary, when a handled error follows a write with a file" do
        it "answers false, because the write was undone" do
          listing = edited_listing(LocalFileHandledListing)
          listing.error_after_the_write = StopAfterTheRowIsWritten.new
          listing.save.should be_false
          expect_raises(Grant::RecordNotSaved, UNDONE) { listing.save! }
        end
      end
    end
    examples_for_an_undone_schema_change(LocalFileListing)
  end

  {% if env("GEMMA_PG_URL") %}
    describe "on PostgreSQL" do
      before_all { make_table(PostgresListing, "id BIGSERIAL PRIMARY KEY, title TEXT, cover_data TEXT") }

      examples_for_an_undone_save("Postgres")
      examples_for_an_undone_schema_change(PostgresListing)
    end
  {% end %}

  {% if env("GEMMA_MYSQL_URL") %}
    describe "on MySQL" do
      before_all { make_table(MysqlListing, "id BIGINT AUTO_INCREMENT PRIMARY KEY, title TEXT, cover_data TEXT") }

      examples_for_an_undone_save("Mysql")

      it "keeps the file of the row that a schema change committed" do
        [StopAfterTheRowIsWritten.new("stop"), Grant::Transaction::Rollback.new].each do |error|
          [false, true].each do |in_savepoint|
            reset_storages
            listing, raised = raise_after_a_schema_change(MysqlListing, error, in_savepoint: in_savepoint)
            if in_savepoint
              refusal = raised || fail("Expected the missing savepoint error")
              refusal.class.should eq(Grant::StatementInvalid)
              refusal.message.to_s.should match(/Error 1305: SAVEPOINT sp_\d+ does not exist/)
            else
              raised.should eq(error.is_a?(Grant::Transaction::Rollback) ? nil : error)
            end
            row = MysqlListing.find!(listing.id)
            {row.title, content_of(row.cover)}.should eq({"second", "replacement"})
            permanent_contents.should eq(["original", "replacement"])
            content_of(listing.cover).should eq("replacement")
          end
        end
      end

      it "deletes the new file when the block raises without a schema change" do
        [StopAfterTheRowIsWritten.new("stop"), Grant::Transaction::Rollback.new].each do |error|
          reset_storages
          listing = edited_listing(MysqlListing)
          raised = begin
            MysqlListing.transaction do
              listing.save!
              raise error
            end
            nil
          rescue exception
            exception
          end
          raised.should eq(error.is_a?(Grant::Transaction::Rollback) ? nil : error)
          content_of(MysqlListing.find!(listing.id).cover).should eq("original")
          permanent_contents.should eq(["original"])
        end
      end
    end
  {% end %}
end
