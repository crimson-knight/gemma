require "../spec_helper"

private class UsePreviousUploadHooks < Gemma::Uploader
  def max_size : Int64?
    3_i64
  end

  def generate_location(metadata : Gemma::FileMetadata) : String
    "old/photo.png"
  end

  def extract_metadata(prefix : Bytes, metadata : Gemma::FileMetadata) : Gemma::FileMetadata
    metadata.custom_metadata["extracted"] = "yes"
    read_metadata_from(prefix, metadata)
  end

  def custom_metadata(io : IO, metadata : Gemma::FileMetadata) : Hash(String, String)
    {"field" => "previous"}
  end

  def detect_mime_type(prefix : Bytes, metadata : Gemma::FileMetadata) : String?
    "image/jpeg"
  end
end

private class InheritPreviousUploadHooks < UsePreviousUploadHooks
end

private class UseCurrentUploadHooks < Gemma::Uploader
  def maximum_file_size_in_bytes : UInt64?
    3_u64
  end

  def generate_storage_location_for(metadata : Gemma::FileMetadata) : String
    "new/photo.png"
  end
end

private class InheritCurrentUploadHooks < UseCurrentUploadHooks
end

private class ChoosePreviousTools < Gemma::Uploader
  include Gemma::UploaderFeatures::RecordImageDimensions
  include Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool

  def self.mime_type_tool : MimeTypeTool
    MimeTypeTool::FilenameExtension
  end

  def self.dimensions_tool : DimensionsTool
    DimensionsTool::IdentifyCommand
  end

  def generate_uid : String
    "custom"
  end
end

private class InheritPreviousTools < ChoosePreviousTools
end

private class RecordPreviousDeletion < Gemma::Storage::Memory
  getter deleted_location : String?

  def delete(id : String) : Nil
    @deleted_location = id
    delete_file_at(id)
  end
end

private class InheritPreviousDeletion < RecordPreviousDeletion
end

private class RecordCurrentDeletion < Gemma::Storage::Memory
  getter deleted_location : String?

  def delete_file_at(storage_location : String) : Nil
    @deleted_location = storage_location
    super
  end
end

private class InheritCurrentDeletion < RecordCurrentDeletion
end

describe "inherited hooks" do
  before_each { reset_storages }

  {UseCurrentUploadHooks, InheritCurrentUploadHooks, UsePreviousUploadHooks, InheritPreviousUploadHooks}.each do |kind|
    it "protects repeated locations on #{kind}" do
      first = kind.upload_to_storage_named("temporary", fakeio("one"))
      second = kind.upload_to_storage_named("temporary", fakeio("two"))
      first.storage_location.should match(/\A(old|new)\/photo-[a-f0-9]{32}\.png\z/)
      second.storage_location.should_not eq(first.storage_location)
      first.open_for_reading(&.gets_to_end).should eq("one")
    end

    it "enforces the inherited byte limit on #{kind}" do
      expect_raises(Gemma::FileExceedsMaximumSizeError, "the file is larger than the 3-byte limit") do
        kind.upload_to_storage_named("temporary", fakeio("four"))
      end
    end
  end

  it "inherits extraction, detection and custom metadata" do
    stored = InheritPreviousUploadHooks.upload_to_storage_named("temporary", fakeio("one"))
    stored.mime_type.should eq("image/jpeg")
    stored.metadata.custom_metadata.should eq({"extracted" => "yes", "field" => "previous"})
  end

  it "inherits both tool choices and the generated stem" do
    InheritPreviousTools.selected_dimensions_tool.identify_command?.should be_true
    InheritPreviousTools.selected_mime_type_tool.filename_extension?.should be_true
    file = InheritPreviousTools.upload_to_storage_named("temporary", fakeio("one"))
    file.storage_location.should match(/\Acustom-[a-f0-9]{32}\.txt\z/)
  end

  it "uses the inherited pre-0.8 storage deletion hook" do
    storage = InheritPreviousDeletion.new
    storage.write_file(fakeio("abc"), "object")
    storage.delete_attached_location("object")
    storage.deleted_location.should eq("object")
    storage.does_file_exist_at?("object").should be_false
  end

  it "uses the inherited current storage deletion hook" do
    storage = InheritCurrentDeletion.new
    storage.write_file(fakeio("abc"), "object")
    storage.delete_attached_location("object")
    storage.deleted_location.should eq("object")
    storage.does_file_exist_at?("object").should be_false
  end
end
