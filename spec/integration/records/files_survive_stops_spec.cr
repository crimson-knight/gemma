# What is left when a save stops at its last step, and when Grant writes columns
# that the saver never edited.
require "../../grant_helper"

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
private def save_and_lose_the_answer(record : DeferredReferenceRecord) : Exception?
  DeferredReferenceRecord.transaction do
    record.save!
    transaction = Grant::Transaction.current_state? || raise "Expected an open transaction"
    transaction.connection.exec "COMMIT"
    transaction.connection.close
  end
  nil
rescue error
  error
end

describe "files survive a save that stops" do
  before_each do
    reset_storages
    DeferredReferenceRecord.clear
  end

  it "keeps the file of a new record when the answer to COMMIT is lost" do
    record = DeferredReferenceRecord.new
    record.cover = IO::Memory.new("uploaded")
    save_and_lose_the_answer(record).should be_a(Grant::StatementInvalid)

    row = DeferredReferenceRecord.first!
    content_of(row.cover).should eq("uploaded")
  end

  it "keeps the replacement, the replaced file and the draft when the answer to COMMIT is lost" do
    record = saved_record("original")
    original = record.cover
    record.cover = IO::Memory.new("replacement")
    save_and_lose_the_answer(record).should be_a(Grant::StatementInvalid)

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

  it "deletes the uploaded file when the database refuses the COMMIT" do
    record = DeferredReferenceRecord.new(parent_id: 9_999_999_i64)
    record.cover = IO::Memory.new("uploaded")
    error = begin
      record.save
      nil
    rescue refused
      refused
    end

    error.should_not be_nil
    error.try(&.message).to_s.should contain("FOREIGN KEY")
    DeferredReferenceRecord.count.should eq(0)
    memory_storage("permanent").contents_by_storage_location.should be_empty
    content_of(record.cover).should eq("uploaded")
    record.cover.try(&.storage_name).should eq("temporary")
  end
end

describe "a save that writes every column" do
  before_each { reset_storages }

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
