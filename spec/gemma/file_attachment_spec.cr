require "../spec_helper"

describe Gemma::FileAttachment do
  before_each { reset_storages }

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

    it "keeps the file it would replace when the promotion fails" do
      attacher = Gemma::FileAttachment.new
      attacher.attach_new_upload(fakeio("old"))
      attacher.move_attached_file_to_permanent_storage
      previous_file = attacher.attached_file || fail("expected an attached file")
      attacher.store_permanently_and_delete_replaced_file

      attacher.attach_new_upload(fakeio("new"))
      cached_file = attacher.attached_file || fail("expected a cached file")
      memory_storage("temporary").delete_file_at(cached_file.storage_location)

      expect_raises(Gemma::FileNotFoundInStorageError) { attacher.store_permanently_and_delete_replaced_file }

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
      expect_raises(Gemma::NoFileAttachedError) { Gemma::FileAttachment.new.attached_file! }
    end
  end
end
