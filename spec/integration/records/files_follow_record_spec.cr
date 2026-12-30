require "./spec_helper"

private def cover_of(book : AttachmentRecord) : Gemma::StoredFile
  book.cover || raise "Expected a cover"
end

describe "Files follow their record" do
  before_each { reset_attachment_records }

  it "restores replacements, removals, lists and destroys on outer rollback" do
    book = saved_attachment_record
    removed = saved_attachment_record
    destroyed = saved_attachment_record
    original = cover_of(book)
    pages = book.list_of_pages
    other = cover_of(removed)
    before = memory_storage("permanent").contents_by_storage_location
    at_release = false

    AttachmentRecord.transaction(joinable: false) do
      AttachmentRecord.transaction do
        book.cover = IO::Memory.new("replacement")
        book.remove_page(pages.first)
        book.save!
        removed.cover = nil
        removed.save!
        destroyed.destroy!
      end
      at_release = before.keys.all? { |id| memory_storage("permanent").does_file_exist_at?(id) }
      raise Grant::Transaction::Rollback.new
    end

    row = AttachmentRecord.find!(book.id)
    removed_row = AttachmentRecord.find!(removed.id)
    destroyed_row = AttachmentRecord.find!(destroyed.id)
    restored = {kept_until_rollback: at_release, storage: memory_storage("permanent").contents_by_storage_location == before,
                row: row.cover == original && row.list_of_pages == pages, record: book.has_cover_changed? && cover_of(book).open_for_reading(&.gets_to_end) == "replacement" && book.list_of_pages == pages.skip(1),
                removed: removed.cover.nil? && removed.has_cover_changed? && removed_row.cover == other, destroyed: !destroyed.destroyed? && destroyed_row.cover == destroyed.cover}
    restored.should eq({kept_until_rollback: true, storage: true, row: true, record: true, removed: true, destroyed: true}),
      "Expected all originals back and promotions gone, got #{restored}"
  end

  it "gives a saved dup its own files and a clone independent pending changes" do
    book = saved_attachment_record
    original = [cover_of(book)] + book.list_of_pages
    copy = book.dup
    copy.save!
    saved = AttachmentRecord.find!(copy.id)
    copies = [cover_of(saved)] + saved.list_of_pages
    distinct = (copies.map(&.storage_location) & original.map(&.storage_location)).empty?
    bytes = copies.map(&.open_for_reading(&.gets_to_end))
    copy_id = copy.id || raise "Expected a saved copy"
    copy.destroy!
    source = AttachmentRecord.find!(book.id)
    book.cover = IO::Memory.new("pending")
    draft = cover_of(book)
    twin = book.clone
    kept_draft = twin.has_cover_changed? && twin.cover.try(&.open_for_reading(&.gets_to_end)) == "pending"
    twin.cover = nil

    distinct.should be_true, "Expected independent locations, got shared files. Original files survive destroy: #{original.map(&.exists_in_storage?)}"
    copy_id.should_not eq(book.id)
    bytes.should eq(["original", "first", "second"])
    copies.any?(&.exists_in_storage?).should be_false
    ([cover_of(source)] + source.list_of_pages).should eq(original)
    original.all?(&.exists_in_storage?).should be_true
    twin.id.should eq(book.id)
    kept_draft.should be_true
    book.cover.should eq(draft)
    draft.exists_in_storage?.should be_true
  end

  it "refuses stale single and list writes before promotion" do
    book = saved_attachment_record
    single = AttachmentRecord.find!(book.id)
    list = AttachmentRecord.find!(book.id)
    book.cover = IO::Memory.new("winner")
    book.remove_all_pages
    book.save!
    single.cover = IO::Memory.new("late")
    list.add_page(IO::Memory.new("extra"))
    before = memory_storage("permanent").contents_by_storage_location
    cache = memory_storage("temporary").contents_by_storage_location
    accepted = {cover: single.save, pages: list.save}
    row = AttachmentRecord.find!(book.id)

    accepted.should eq({cover: false, pages: false}), "Expected both stale saves to return false, got #{accepted}"
    single.errors[:cover].should eq(["was changed by someone else; reload and try again"])
    list.errors[:pages].should eq(["was changed by someone else; reload and try again"])
    single.errors[:base].should be_empty
    list.errors[:base].should be_empty
    single.errors[0].should be_a(Grant::Error)
    list.errors[0].should be_a(Grant::Error)
    row.cover.should eq(book.cover)
    row.list_of_pages.should be_empty
    memory_storage("permanent").contents_by_storage_location.should eq(before)
    memory_storage("temporary").contents_by_storage_location.should eq(cache)
  end

  it "reload discards pending uploads and removals before an unrelated save" do
    book = saved_attachment_record
    writer = AttachmentRecord.find!(book.id)
    writer.cover = IO::Memory.new("current")
    writer.save!
    book.cover = IO::Memory.new("draft")
    draft = cover_of(book)
    book.remove_all_pages
    book.reload
    state = {fresh: book.cover == writer.cover && book.list_of_pages == writer.list_of_pages,
             dirty: book.has_cover_changed? || book.have_pages_changed?, cached: draft.exists_in_storage?}
    book.title = "edited"
    saved = book.save
    row = AttachmentRecord.find!(book.id)

    state.should eq({fresh: true, dirty: false, cached: false}), "Expected a clean reload, got #{state}. Title saved: #{saved}"
    saved.should be_true
    row.cover.should eq(writer.cover)
    row.list_of_pages.should eq(writer.list_of_pages)
    row.title.should eq("edited")
  end

  it "restores the draft for retry when around_update stops after promotion" do
    book = saved_attachment_record
    old = cover_of(book)
    before = memory_storage("permanent").contents_by_storage_location
    book.cover = IO::Memory.new("retry")
    draft = cover_of(book)
    book.halt_update = true
    raise "Update unexpectedly succeeded" if book.save
    promoted = book.observed || raise "Callback did not see a cover"
    raise "Callback ran before promotion" unless promoted.storage_name == "permanent"
    state = {leaked: promoted.exists_in_storage?, cached: book.cover == draft && draft.exists_in_storage?, dirty: book.has_cover_changed?,
             row: AttachmentRecord.find!(book.id).cover == old, storage: memory_storage("permanent").contents_by_storage_location == before}
    reason = book.save_failure_error
    book.halt_update = false
    retried = book.save

    state.should eq({leaked: false, cached: true, dirty: true, row: true, storage: true}), "Expected a retryable draft, got #{state}"
    reason.should be_a(Grant::RecordNotSaved)
    reason.message.should eq("Could not process AttachmentRecord: the save was halted before the record was persisted")
    retried.should be_true
    cover_of(AttachmentRecord.find!(book.id)).open_for_reading(&.gets_to_end).should eq("retry")
    old.exists_in_storage?.should be_false
    draft.exists_in_storage?.should be_false
  end

  it "deletes superseded uploads immediately and leaves form references alone" do
    book = saved_attachment_record
    external = Gemma.upload_to_temporary_storage(IO::Memory.new("form"))
    book.cover = Gemma::TemporaryFileReference.new(external.storage_location, "temporary")
    book.cover = IO::Memory.new("draft")
    draft = cover_of(book)
    book.cover = IO::Memory.new("final")
    book.list_of_pages = [IO::Memory.new("first draft"), Gemma::TemporaryFileReference.new(external.storage_location, "temporary")]
    page = book.list_of_pages.first
    book.remove_all_pages

    remaining = {draft: draft.exists_in_storage?, page: page.exists_in_storage?, form: external.exists_in_storage?, current: cover_of(book).exists_in_storage?}
    remaining.should eq({draft: false, page: false, form: true, current: true}), "Expected only the form and current upload, got #{remaining}"
  end

  it "keeps the draft retryable on an abort, a failed statement and a raised error" do
    AttachmentRecord.new(title: "duplicate").save!
    {"abort", "duplicate", "raise"}.each do |title|
      book = saved_attachment_record
      original = cover_of(book)
      before = memory_storage("permanent").contents_by_storage_location
      book.cover = IO::Memory.new("retry")
      draft = cover_of(book)
      book.title = title

      case title
      when "abort"
        book.save.should be_false
        book.errors[0].should be_a(Grant::Error)
        book.errors[:base].should eq(["stopped after promotion"])
      when "duplicate"
        book.save.should be_false
        error = book.save_failure_error.statement_error.should be_a(Grant::RecordNotUnique)
        error.message.should eq("UNIQUE constraint failed: attachment_records.title")
      when "raise"
        error = expect_raises(IO::Error, "write interrupted") { book.save }
        error.message.should eq("write interrupted")
      end

      book.observed.try(&.storage_name).should eq("permanent")
      memory_storage("permanent").contents_by_storage_location.should eq(before)
      AttachmentRecord.find!(book.id).cover.should eq(original)
      book.cover_data.should eq(original)
      book.cover.should eq(draft)
      draft.exists_in_storage?.should be_true
      book.has_cover_changed?.should be_true
      book.title = nil
      book.save.should be_true
      cover_of(AttachmentRecord.find!(book.id)).open_for_reading(&.gets_to_end).should eq("retry")
      draft.exists_in_storage?.should be_false
    end
  end
end
