require "spec"
require "../../src/gemma"
require "../support/builders"
require "../support/known_defect"
require "../support/file_system_storages"

private class StableAvatarUploader < Gemma::Uploader
  def generate_storage_location_for(metadata : Gemma::FileMetadata) : String
    "avatars/current.png"
  end
end

describe Gemma::Uploader do
  before_each { reset_storages }

  describe "#upload_file" do
    it "keeps both uploads by inserting a unique part before the extension" do
      uploader = StableAvatarUploader.new("permanent")
      first = uploader.upload_file(fakeio("first"))
      second = uploader.upload_file(fakeio("second"))
      contents = {first.open_for_reading(&.gets_to_end), second.open_for_reading(&.gets_to_end)}
      ids = {first.storage_location, second.storage_location}
      {first.storage_location.matches?(/\Aavatars\/current[^\/]+\.png\z/), second.storage_location.matches?(/\Aavatars\/current[^\/]+\.png\z/), contents}.should eq({true, true, {"first", "second"}}),
        "Generated locations must preserve both files. Got #{ids} holding #{contents}."
    end

    it "preserves an absent client filename on disk promotion" do
      with_file_system_storages do |_root|
        cached = Gemma.upload_to_temporary_storage(fakeio("receipt"))
        raise "Expected an unnamed upload" if cached.original_filename
        stored = Gemma.upload_to_permanent_storage(cached)
        stored.original_filename.should be_nil, "An unnamed upload must stay unnamed. Got #{stored.original_filename}."
      end
    end
  end
end

describe Gemma do
  describe ".with_temporary_copy_of" do
    it "closes and deletes its temporary file after success and leaves a caller's file open" do
      caller_file = tempfile("original")
      temporary = nil
      begin
        Gemma.with_temporary_copy_of(caller_file) { |file| raise "Expected the supplied file" unless file.same?(caller_file) }
        Gemma.with_temporary_copy_of(fakeio("copy")) { |file| temporary = file }
        copy = temporary || raise "Expected a temporary file"
        state = {copy.closed?, File.exists?(copy.path), caller_file.closed?, File.exists?(caller_file.path)}
        state.should eq({true, false, false, true}), "Only the temporary file must be closed and deleted. Got {closed, exists} for copy and caller #{state}."
      ensure
        if leftover = temporary
          leftover.close
          File.delete?(leftover.path)
        end
        caller_file.close
        File.delete?(caller_file.path)
      end
    end

    it "closes and deletes its temporary file when the block raises" do
      temporary = nil
      begin
        begin
          Gemma.with_temporary_copy_of(fakeio("copy")) do |file|
            temporary = file
            raise IO::Error.new("Cannot read receipt")
          end
          raise "Expected the block error to propagate"
        rescue error : IO::Error
          raise error unless error.message == "Cannot read receipt"
        end
        copy = temporary || raise "Expected a temporary file"
        state = {copy.closed?, File.exists?(copy.path)}
        state.should eq({true, false}), "The temporary file must be closed and deleted after an exception. Got {closed, exists} #{state}."
      ensure
        if leftover = temporary
          leftover.close
          File.delete?(leftover.path)
        end
      end
    end
  end
end

describe Gemma::StoredFile do
  describe "#hash" do
    it "finds an equal file with different metadata in a set" do
      first = Gemma::StoredFile.new("same", "permanent", Gemma::FileMetadata.new(size_in_bytes: 1_u64))
      second = Gemma::StoredFile.new("same", "permanent", Gemma::FileMetadata.new(size_in_bytes: 2_u64))
      raise "Expected equal files" unless first == second
      {first.hash == second.hash, Set{first}.includes?(second)}.should eq({true, true}),
        "Equal files must have equal hashes and match in a set. Got hashes #{first.hash} and #{second.hash}."
    end
  end
end

describe Gemma::FileAttachment do
  before_each { reset_storages }

  describe "#upload_file" do
    it "passes context to the uploader alongside explicit custom metadata" do
      attacher = Gemma::FileAttachment.new
      attacher.upload_context["album"] = "trips"
      attacher.attach_new_upload(fakeio("photo"), custom_metadata: {"camera" => "phone"})
      fields = attacher.attached_file!.metadata.custom_metadata
      {fields["album"]?, fields["camera"]?}.should eq({"trips", "phone"}), "Custom fields must include context and explicit metadata. Got #{fields}."
    end
  end
end
