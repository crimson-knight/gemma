require "../spec_helper"

private class LoseFileBeforeOpening < Gemma::Storage::Memory
  def does_file_exist_at?(storage_location : String) : Bool
    true
  end
end

describe Gemma::FileAttachment do
  before_each { reset_storages }

  it "reports a missing reference when the upload vanishes at open" do
    Gemma.configure(&.temporary_storage=(LoseFileBeforeOpening.new))
    expect_raises(Gemma::FileNotInTemporaryStorageError, "no cached file \"lost\"") do
      Gemma::FileAttachment.new.attach_temporary_file_from_reference(Gemma::TemporaryFileReference.new("lost", "temporary"))
    end
  ensure
    reset_storages
  end

  it "merges context when copying a stored file" do
    attachment = Gemma::FileAttachment.new
    attachment.upload_context["album"] = "summer"
    source = Gemma.upload_to_permanent_storage(fakeio("hello"), custom_metadata: {"credit" => "author"})
    attachment.attach_new_upload(source)
    attachment.attached_file!.metadata.custom_metadata.should eq({"album" => "summer", "credit" => "author"})
  end

  it "refreshes metadata and releases ownership at the same location" do
    attachment = Gemma::FileAttachment.new
    attachment.attach_new_upload(fakeio("one"))
    draft = attachment.attached_file!
    draft.storage_holding_this_file.write_file(fakeio("longer"), draft.storage_location)
    attachment.attach_temporary_file_from_reference(draft)
    attachment.attached_file!.size_in_bytes.should eq(6_u64)
    attachment.owns_draft?.should be_false
    attachment.attach_new_upload(nil)
    draft.exists_in_storage?.should be_true
  end

  describe "#store_permanently_and_delete_replaced_file" do
    it "promotes a newly cached file to permanent storage" do
      attacher = Gemma::FileAttachment.new
      attacher.attach_new_upload(fakeio("cached"))

      attacher.store_permanently_and_delete_replaced_file

      attacher.is_file_in_permanent_storage?.should be_true
      attacher.attached_file.try(&.open_for_reading(&.gets_to_end)).should eq("cached")
    end

    it "deletes the file it replaces" do
      attacher = Gemma::FileAttachment.new
      attacher.attach_new_upload(fakeio("old"))
      attacher.move_attached_file_to_permanent_storage
      previous_file = attacher.attached_file || fail("expected an attached file")
      attacher.store_permanently_and_delete_replaced_file

      attacher.attach_new_upload(fakeio("new"))
      attacher.store_permanently_and_delete_replaced_file

      previous_file.exists_in_storage?.should be_false
    end

    it "leaves the replaced file until it is called, so the app can save its row first" do
      attacher = Gemma::FileAttachment.new
      attacher.attach_new_upload(fakeio("old"))
      attacher.store_permanently_and_delete_replaced_file
      previous_file = attacher.attached_file || fail("expected an attached file")

      attacher.attach_new_upload(fakeio("new"))
      attacher.move_attached_file_to_permanent_storage
      row = attacher.json_for_database_column || fail("expected a file for the row")
      previous_file.exists_in_storage?.should be_true

      attacher.store_permanently_and_delete_replaced_file
      previous_file.exists_in_storage?.should be_false
      Gemma::StoredFile.from_json(row).open_for_reading(&.gets_to_end).should eq("new")
    end

    it "keeps the file it would replace when the promotion fails" do
      attacher = Gemma::FileAttachment.new
      attacher.attach_new_upload(fakeio("old"))
      attacher.move_attached_file_to_permanent_storage
      previous_file = attacher.attached_file || fail("expected an attached file")
      attacher.store_permanently_and_delete_replaced_file

      attacher.attach_new_upload(fakeio("new"))
      cached_file = attacher.attached_file || fail("expected a cached file")
      memory_storage("temporary").delete_file_at(cached_file.storage_location)

      expect_raises(Gemma::FileNotFoundInStorageError, "file #{cached_file.storage_location.inspect} not found on storage") { attacher.store_permanently_and_delete_replaced_file }

      previous_file.exists_in_storage?.should be_true
    end

    it "clears dirty tracking" do
      attacher = Gemma::FileAttachment.new
      attacher.attach_new_upload(fakeio)

      attacher.store_permanently_and_delete_replaced_file

      attacher.has_attached_file_changed?.should be_false
    end
  end

  it "has no finalize method for the garbage collector to call" do
    Gemma::FileAttachment.new.responds_to?(:finalize).should be_false
  end

  describe "#attached_file!" do
    it "raises Gemma::NoFileAttachedError when nothing is attached" do
      expect_raises(Gemma::NoFileAttachedError, "no file is attached") { Gemma::FileAttachment.new.attached_file! }
    end
  end
end
