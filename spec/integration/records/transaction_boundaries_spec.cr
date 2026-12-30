require "./spec_helper"

describe "attachment transaction boundaries" do
  before_each { reset_attachment_records }

  {true, false}.each do |rollback|
    it "saves after a competing save, reload and #{rollback ? "rollback" : "commit"}" do
      book = saved_attachment_record
      original = book.cover
      pages = book.list_of_pages
      other = AttachmentRecord.find!(book.id)
      AttachmentRecord.transaction do
        book.cover = fakeio("mine")
        book.add_page(fakeio("mine"))
        book.save!
        other.reload
        other.cover = fakeio("winner")
        other.list_of_pages = [fakeio("winner")]
        other.save!
        book.reload
        book.cover.should eq(other.cover)
        book.list_of_pages.should eq(other.list_of_pages)
        raise Grant::Transaction::Rollback.new if rollback
      end
      row = AttachmentRecord.find!(book.id)
      book.cover.should eq(row.cover)
      book.list_of_pages.should eq(row.list_of_pages)
      book.cover.try(&.exists_in_storage?).should be_true
      book.list_of_pages.all?(&.exists_in_storage?).should be_true
      book.cover.should eq(original) if rollback
      book.list_of_pages.should eq(pages) if rollback
      reachable = ([other.cover] + other.list_of_pages).compact.select { |file| file.storage_name == "temporary" }
      memory_storage("temporary").contents_by_storage_location.keys.sort!.should eq(reachable.map(&.storage_location).sort!)
      book.save.should be_true
    end
  end

  it "keeps a duplicate retryable after two releases and an enclosing rollback" do
    source = saved_attachment_record
    original = memory_storage("permanent").contents_by_storage_location
    copy = source.dup
    AttachmentRecord.transaction(joinable: false) do
      AttachmentRecord.transaction(requires_new: true, joinable: false) do
        copy.save!
      end
      copy.new_record?.should be_false
      raise Grant::Transaction::Rollback.new
    end
    copy.new_record?.should be_true
    copy.id.should be_nil
    memory_storage("permanent").contents_by_storage_location.should eq(original)
    source.destroy!
    copy.save!
    copy.reload
    copy.cover.try(&.open_for_reading(&.gets_to_end)).should eq("original")
    copy.list_of_pages.map(&.open_for_reading(&.gets_to_end)).should eq(["first", "second"])
  end

  it "restores a released deletion and deletes the current files on a later stale delete" do
    source = saved_attachment_record
    other = AttachmentRecord.find!(source.id)
    source.cover = fakeio("new")
    source.save!
    original = memory_storage("permanent").contents_by_storage_location
    AttachmentRecord.transaction(joinable: false) do
      AttachmentRecord.transaction(requires_new: true) { other.delete }
      memory_storage("permanent").contents_by_storage_location.should eq(original)
      raise Grant::Transaction::Rollback.new
    end
    other.destroyed?.should be_false
    AttachmentRecord.find!(source.id).cover.should eq(source.cover)
    other.delete
    memory_storage("permanent").contents_by_storage_location.should be_empty
  end

  it "keeps a later draft when a save halts after an earlier save in one transaction" do
    book = saved_attachment_record
    AttachmentRecord.transaction(joinable: false) do
      book.cover = fakeio("first edit")
      book.save!
      first = book.cover
      book.halt_update = true
      book.cover = fakeio("second edit")
      draft = book.cover
      book.save.should be_false
      book.cover.should eq(draft)
      AttachmentRecord.find!(book.id).cover.should eq(first)
      book.halt_update = false
      book.save.should be_true
      first.try(&.exists_in_storage?).should be_true
    end
    book.reload
    book.cover.try(&.open_for_reading(&.gets_to_end)).should eq("second edit")
    memory_storage("temporary").contents_by_storage_location.should be_empty
    memory_storage("permanent").contents_by_storage_location.size.should eq(3)
  end

  it "keeps the saved version available for retry after reload and rollback" do
    book = saved_attachment_record
    original = book.cover
    AttachmentRecord.transaction do
      book.cover = fakeio("kept")
      book.save!
      book.reload
      raise Grant::Transaction::Rollback.new
    end
    book.cover_data.should eq(original)
    book.has_cover_changed?.should be_true
    book.cover.try(&.open_for_reading(&.gets_to_end)).should eq("kept")
    book.save!
    book.reload
    book.cover.try(&.open_for_reading(&.gets_to_end)).should eq("kept")
    memory_storage("temporary").contents_by_storage_location.should be_empty
  end
end

class AttachmentInNamedStore < Grant::Base
  connection record_walk
  table attachment_records
  column id : Int64, primary: true
  include Gemma::Grant::ModelWithAttachedFiles
  has_one_attached_file :cover, temporary_storage_name: "staging", permanent_storage_name: "archive"
  has_many_attached_files :pages, temporary_storage_name: "staging", permanent_storage_name: "archive"
end

describe "named attachment stores" do
  it "uses the selected stores for single files, lists and copies" do
    reset_attachment_records
    Gemma.settings.register_additional_storage_named("staging", Gemma::Storage::Memory.new)
    Gemma.settings.register_additional_storage_named("archive", Gemma::Storage::Memory.new)
    book = AttachmentInNamedStore.new
    book.cover = fakeio("front")
    book.add_page(fakeio("page"))
    book.cover.try(&.storage_name).should eq("staging")
    book.list_of_pages.first.storage_name.should eq("staging")
    book.save!
    book.reload
    book.cover.try(&.storage_name).should eq("archive")
    book.list_of_pages.first.storage_name.should eq("archive")
    copy = book.dup
    copy.cover.try(&.storage_name).should eq("staging")
    copy.list_of_pages.first.storage_name.should eq("staging")
    copy.save!
    copy.cover.try(&.storage_name).should eq("archive")
  end
end
