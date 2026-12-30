# What is left when a save stops at its last step, and when Grant writes columns
# that the saver never edited.
require "../../grant_helper"
require "log/spec"

# A database of its own, whose file stays until the suite ends: these examples
# close connections, and the next one has to find the same rows.
STOPPED_SAVES_DATABASE_PATH = File.join(Dir.tempdir, "gemma-stopped-saves-#{Process.pid}.db")
Grant::Connections << Grant::Adapter::Sqlite.new(name: "stopped_saves", url: "sqlite3:#{STOPPED_SAVES_DATABASE_PATH}")

Spec.after_suite do
  {"", "-wal", "-shm"}.each { |suffix| File.delete?(STOPPED_SAVES_DATABASE_PATH + suffix) }
end

# Grant writes every column of this model at each save.
class EveryColumnListing < Grant::Base
  connection stopped_saves
  table every_column_listings
  partial_updates false

  column id : Int64, primary: true
  column title : String?

  include Gemma::Grant::ModelWithAttachedFiles

  has_one_attached_file :floor_plan
  has_many_attached_files :documents
end

EveryColumnListing.adapter.open do |database|
  database.exec "DROP TABLE IF EXISTS every_column_listings"
  database.exec "CREATE TABLE every_column_listings (id INTEGER PRIMARY KEY, title TEXT, floor_plan_data TEXT, documents_data TEXT)"
end

# *parent_id* has to name an existing row when the transaction commits.
class DeferredReferenceRecord < Grant::Base
  connection stopped_saves
  table deferred_reference_records

  column id : Int64, primary: true
  column parent_id : Int64?

  include Gemma::Grant::ModelWithAttachedFiles

  has_one_attached_file :cover
end

DeferredReferenceRecord.adapter.open do |database|
  database.exec "DROP TABLE IF EXISTS deferred_reference_records"
  database.exec "CREATE TABLE deferred_reference_records (id INTEGER PRIMARY KEY, parent_id INTEGER REFERENCES deferred_reference_records(id) DEFERRABLE INITIALLY DEFERRED, cover_data TEXT)"
end

# Shares the connection and has no attachments, so Gemma sees nothing of its
# transactions.
class PlainStoppedRecord < Grant::Base
  connection stopped_saves
  table plain_stopped_records

  column id : Int64, primary: true
end

# Its first callback surrounds Gemma's, and handles an error raised after the write.
class HandledErrorRecord < Grant::Base
  connection stopped_saves
  table handled_error_records

  column id : Int64, primary: true

  around_save :handle_the_error
  include Gemma::Grant::ModelWithAttachedFiles

  has_one_attached_file :cover
  after_save :stop_when_asked

  @[JSON::Field(ignore: true)]
  @[YAML::Field(ignore: true)]
  property? stops_after_the_write = false

  private def handle_the_error(block : Proc(Nil)) : Nil
    block.call
  rescue StopAfterTheWrite
  end

  private def stop_when_asked : Nil
    raise StopAfterTheWrite.new if stops_after_the_write?
  end
end

class StopAfterTheWrite < Exception
end

HandledErrorRecord.adapter.open do |database|
  database.exec "DROP TABLE IF EXISTS handled_error_records"
  database.exec "CREATE TABLE handled_error_records (id INTEGER PRIMARY KEY, cover_data TEXT)"
end

private CONFLICT_MESSAGE = "was changed by someone else; reload and try again"

private def content_of(file : Gemma::StoredFile?) : String
  return "(none)" unless file
  file.exists_in_storage? ? file.open_for_reading(&.gets_to_end) : "(missing)"
end

private def saved_record(content : String) : DeferredReferenceRecord
  record = DeferredReferenceRecord.new
  record.cover = IO::Memory.new(content)
  record.save!
  record
end

private def saved_listing : EveryColumnListing
  listing = EveryColumnListing.new(title: "first")
  listing.floor_plan = IO::Memory.new("old plan")
  listing.list_of_documents = [IO::Memory.new("old document")]
  listing.save!
  listing
end

# Saves *record* so that the database keeps the row while Grant gets no answer to
# its COMMIT: the row is committed first, and then the connection closes.
private def save_and_lose_the_answer(record : DeferredReferenceRecord) : Nil
  lose_the_answer { record.save! }
end

private LOST_ANSWER = "cannot commit - no transaction is active"

private def lose_the_answer(& : ->) : Nil
  raised = expect_raises(Grant::StatementInvalid, LOST_ANSWER) do
    DeferredReferenceRecord.transaction do
      yield
      commit_and_close
    end
  end
  raised.class.should eq(Grant::StatementInvalid)
end

private def commit_and_close : Nil
  transaction = Grant::Transaction.current_state? || raise "Expected an open transaction"
  transaction.connection.exec "COMMIT"
  transaction.connection.close
end

# Leaves the block with `return`, so Grant commits on the way out.
private def save_and_return(record : DeferredReferenceRecord, answer_is_lost : Bool) : Nil
  DeferredReferenceRecord.transaction do
    record.save!
    commit_and_close if answer_is_lost
    return
  end
end

private def stored_contents : Array(String)
  memory_storage("permanent").contents_by_storage_location.values.map { |bytes| String.new(bytes) }.sort!
end

describe "files survive a save that stops" do
  before_each do
    reset_storages
    DeferredReferenceRecord.clear
  end

  it "keeps the file of a new record when the answer to COMMIT is lost" do
    record = DeferredReferenceRecord.new
    record.cover = IO::Memory.new("uploaded")
    save_and_lose_the_answer(record)

    row = DeferredReferenceRecord.first!
    content_of(row.cover).should eq("uploaded")
  end

  it "keeps the replacement, the replaced file and the draft when the answer to COMMIT is lost" do
    record = saved_record("original")
    original = record.cover
    record.cover = IO::Memory.new("replacement")
    save_and_lose_the_answer(record)

    row = DeferredReferenceRecord.find!(record.id)
    content_of(row.cover).should eq("replacement")
    content_of(original).should eq("original")
    record.has_cover_changed?.should be_true
    record.cover.try(&.storage_name).should eq("temporary")
    content_of(record.cover).should eq("replacement")

    record.save.should be_false
    record.errors[:cover].should eq([CONFLICT_MESSAGE])
    content_of(DeferredReferenceRecord.find!(record.id).cover).should eq("replacement")
  end

  it "keeps the uploaded file and the draft when the database refuses the COMMIT" do
    record = DeferredReferenceRecord.new(parent_id: 9_999_999_i64)
    record.cover = IO::Memory.new("uploaded")
    expect_raises(Grant::InvalidForeignKey, "FOREIGN KEY constraint failed") { record.save }
    DeferredReferenceRecord.count.should eq(0)
    stored_contents.should eq(["uploaded"])
    content_of(record.cover).should eq("uploaded")
    record.cover.try(&.storage_name).should eq("temporary")
  end

  it "logs the storage and location of the file it keeps" do
    record = DeferredReferenceRecord.new
    record.cover = IO::Memory.new("uploaded")
    Log.capture("gemma") do |logs|
      save_and_lose_the_answer(record)
      stored_contents.should eq(["uploaded"])
      location = memory_storage("permanent").contents_by_storage_location.keys.first
      logs.check(:warn, "kept permanent:#{location}: nothing confirmed that its row was undone, so the row may name it")
    end
  end

  it "keeps the saved file when cleanup by age took the draft before the save" do
    record = saved_record("original")
    record.cover = IO::Memory.new("replacement")
    while Gemma.delete_temporary_files_older_than(0.seconds).zero?
      Fiber.yield
    end
    expect_raises(Gemma::FileNotFoundInStorageError, /file ".*" not found on storage/) { record.save }

    content_of(DeferredReferenceRecord.find!(record.id).cover).should eq("original")
    stored_contents.should eq(["original"])
  end

  it "keeps the file when the block is left with return and the answer to COMMIT is lost" do
    record = DeferredReferenceRecord.new
    record.cover = IO::Memory.new("uploaded")
    raised = expect_raises(Grant::StatementInvalid, LOST_ANSWER) { save_and_return(record, answer_is_lost: true) }
    raised.class.should eq(Grant::StatementInvalid)

    content_of(DeferredReferenceRecord.first!.cover).should eq("uploaded")
  end

  it "keeps the file when the block is left with return and the database refuses the COMMIT" do
    record = DeferredReferenceRecord.new(parent_id: 9_999_999_i64)
    record.cover = IO::Memory.new("uploaded")
    expect_raises(Grant::InvalidForeignKey, "FOREIGN KEY constraint failed") { save_and_return(record, answer_is_lost: false) }

    DeferredReferenceRecord.count.should eq(0)
    stored_contents.should eq(["uploaded"])
  end

  it "keeps the file of a save inside a savepoint when the answer to the outer COMMIT is lost" do
    record = DeferredReferenceRecord.new
    record.cover = IO::Memory.new("uploaded")
    lose_the_answer { DeferredReferenceRecord.transaction(requires_new: true) { record.save! } }

    content_of(DeferredReferenceRecord.first!.cover).should eq("uploaded")
  end
end

describe "files of a save whose transaction is undone" do
  before_each do
    reset_storages
    DeferredReferenceRecord.clear
  end

  it "deletes the new file and keeps the old one when the block of the outer transaction raises" do
    record = saved_record("original")
    record.cover = IO::Memory.new("replacement")
    expect_raises(StopAfterTheWrite, "stop") do
      DeferredReferenceRecord.transaction do
        record.save!
        raise StopAfterTheWrite.new("stop")
      end
    end

    content_of(DeferredReferenceRecord.find!(record.id).cover).should eq("original")
    stored_contents.should eq(["original"])
    content_of(record.cover).should eq("replacement")
  end

  it "deletes the new file and keeps the old one when only the savepoint is undone" do
    record = saved_record("original")
    record.cover = IO::Memory.new("replacement")
    DeferredReferenceRecord.transaction do
      DeferredReferenceRecord.transaction(requires_new: true) do
        record.save!
        raise Grant::Transaction::Rollback.new
      end
    end

    content_of(DeferredReferenceRecord.find!(record.id).cover).should eq("original")
    stored_contents.should eq(["original"])
  end

  it "keeps both files when the transaction of a model without attachments is undone" do
    record = saved_record("original")
    record.cover = IO::Memory.new("replacement")
    expect_raises(StopAfterTheWrite, "stop") do
      PlainStoppedRecord.transaction do
        record.save!
        raise StopAfterTheWrite.new("stop")
      end
    end

    content_of(DeferredReferenceRecord.find!(record.id).cover).should eq("original")
    stored_contents.should eq(["original", "replacement"])
  end

  it "keeps the file that the row names when the app handles an error raised after the write" do
    HandledErrorRecord.clear
    record = HandledErrorRecord.new
    record.cover = IO::Memory.new("original")
    record.save!
    record.cover = IO::Memory.new("replacement")
    record.stops_after_the_write = true
    record.save

    content_of(HandledErrorRecord.find!(record.id).cover).should eq("original")
    stored_contents.should eq(["original"])
    record.has_cover_changed?.should be_true
  end
end

describe "files of a destroy" do
  before_each do
    reset_storages
    DeferredReferenceRecord.clear
  end

  it "keeps the file when the outer transaction is undone" do
    record = saved_record("original")
    expect_raises(StopAfterTheWrite, "stop") do
      DeferredReferenceRecord.transaction do
        record.destroy.should be_true
        stored_contents.should eq(["original"])
        raise StopAfterTheWrite.new("stop")
      end
    end

    content_of(DeferredReferenceRecord.find!(record.id).cover).should eq("original")
  end

  it "keeps the file when only the savepoint is undone" do
    record = saved_record("original")
    DeferredReferenceRecord.transaction do
      DeferredReferenceRecord.transaction(requires_new: true) do
        record.destroy.should be_true
        raise Grant::Transaction::Rollback.new
      end
    end

    content_of(DeferredReferenceRecord.find!(record.id).cover).should eq("original")
  end

  it "deletes the file after the outer transaction commits" do
    record = saved_record("original")
    DeferredReferenceRecord.transaction do
      DeferredReferenceRecord.transaction(requires_new: true) { record.destroy.should be_true }
      stored_contents.should eq(["original"])
    end

    DeferredReferenceRecord.count.should eq(0)
    stored_contents.should be_empty
  end

  it "keeps the file when the answer to COMMIT is lost" do
    record = saved_record("original")
    lose_the_answer { record.destroy.should be_true }

    DeferredReferenceRecord.count.should eq(0)
    stored_contents.should eq(["original"])
  end
end

describe "a save that writes every column" do
  before_each { reset_storages }

  it "restores a single file and a list reloaded inside another database's transaction" do
    listing = saved_listing
    reader = EveryColumnListing.find!(listing.id)
    EveryColumnListing.transaction do
      IntegrationUser.transaction do
        listing.floor_plan = IO::Memory.new("new plan")
        listing.list_of_documents = [IO::Memory.new("new document")]
        listing.save!
        reader.reload
        content_of(reader.floor_plan).should eq("new plan")
        content_of(reader.list_of_documents.first).should eq("new document")
      end
      stored_contents.should eq(["new document", "new plan", "old document", "old plan"])
      raise Grant::Transaction::Rollback.new
    end
    content_of(reader.floor_plan).should eq("old plan")
    content_of(reader.list_of_documents.first).should eq("old document")
    stored_contents.should eq(["old document", "old plan"])
    listing.save!
    stored_contents.should eq(["new document", "new plan"])
  end

  it "refuses a title save whose attachments someone else has replaced" do
    listing = saved_listing
    stale = EveryColumnListing.find!(listing.id)
    fresh = EveryColumnListing.find!(listing.id)
    fresh.floor_plan = IO::Memory.new("newer plan")
    fresh.list_of_documents = [IO::Memory.new("newer document")]
    fresh.save!
    stale.title = "renamed"
    accepted = stale.save

    row = EveryColumnListing.find!(listing.id)
    {content_of(row.floor_plan), row.list_of_documents.map { |file| content_of(file) }}.should eq({"newer plan", ["newer document"]})
    accepted.should be_false
    stale.errors[:floor_plan].should eq([CONFLICT_MESSAGE])
    stale.errors[:documents].should eq([CONFLICT_MESSAGE])
    row.title.should eq("first")
    stale.title.should eq("renamed")
  end

  it "names only the attachment that changed and keeps the draft of the other" do
    listing = saved_listing
    stale = EveryColumnListing.find!(listing.id)
    fresh = EveryColumnListing.find!(listing.id)
    fresh.floor_plan = IO::Memory.new("newer plan")
    fresh.save!
    stale.list_of_documents = [IO::Memory.new("draft document")]

    stale.save.should be_false
    stale.errors[:floor_plan].should eq([CONFLICT_MESSAGE])
    stale.errors[:documents].should be_empty
    stale.list_of_documents.map { |file| content_of(file) }.should eq(["draft document"])
    row = EveryColumnListing.find!(listing.id)
    {content_of(row.floor_plan), row.list_of_documents.map { |file| content_of(file) }}.should eq({"newer plan", ["old document"]})
  end

  it "accepts a title save when the attachments are unchanged" do
    listing = saved_listing
    stale = EveryColumnListing.find!(listing.id)
    fresh = EveryColumnListing.find!(listing.id)
    fresh.title = "other"
    fresh.save!
    stale.title = "renamed"

    stale.save.should be_true
    row = EveryColumnListing.find!(listing.id)
    {row.title, content_of(row.floor_plan)}.should eq({"renamed", "old plan"})
  end
end
