require "../spec_helper"

class UploaderWithCustomMetadata < Gemma::Uploader
  def read_custom_metadata_from(first_bytes_of_file : IO, metadata : Gemma::FileMetadata) : Hash(String, String)
    text = first_bytes_of_file.gets_to_end

    {
      "custom"      => "value",
      "first_bytes" => text,
      "twice"       => text * 2,
      "seen_type"   => metadata.mime_type || "unknown",
      "size"        => "1",
    }
  end
end

class UploaderMeasuringAspect < Gemma::Uploader
  include Gemma::UploaderFeatures::RecordImageDimensions

  def read_custom_metadata_from(first_bytes_of_file : IO, metadata : Gemma::FileMetadata) : Hash(String, String)
    fields = {} of String => String
    if dimensions = metadata.dimensions_in_pixels
      width, height = dimensions
      fields["aspect"] = (width / height).to_s
    end
    metadata.mime_type = "image/svg+xml"
    metadata.custom_metadata["leak"] = "x"
    fields
  end
end

describe "Gemma::Uploader#read_custom_metadata_from" do
  before_each { reset_storages }

  it "adds fields computed from the upload's bytes" do
    uploaded_file = UploaderWithCustomMetadata.upload_to_storage_named("permanent", fakeio("file"))

    uploaded_file.metadata.custom_metadata["custom"].should eq("value")
    uploaded_file.metadata.custom_metadata["first_bytes"].should eq("file")
    uploaded_file.metadata.custom_metadata["twice"].should eq("filefile")
  end

  it "sees the metadata found before it" do
    UploaderWithCustomMetadata.upload_to_storage_named("permanent", image).metadata.custom_metadata["seen_type"].should eq("image/png")
  end

  it "cannot set a built-in field" do
    uploaded_file = UploaderWithCustomMetadata.upload_to_storage_named("permanent", fakeio("file"))

    uploaded_file.size_in_bytes.should eq(4)
    uploaded_file.metadata.custom_metadata.has_key?("size").should be_false
  end

  it "sees the dimensions a plugin found" do
    UploaderMeasuringAspect.upload_to_storage_named("permanent", image("320x180.jpg")).metadata.custom_metadata["aspect"].should eq((320 / 180).to_s)
  end

  it "cannot change built-in fields or custom fields through the metadata it receives" do
    uploaded_file = UploaderMeasuringAspect.upload_to_storage_named("permanent", image)

    uploaded_file.mime_type.should eq("image/png")
    uploaded_file.metadata.custom_metadata.has_key?("leak").should be_false
  end

  it "applies to a verified cached reference as well" do
    cached = UploaderWithCustomMetadata.upload_to_storage_named("temporary", fakeio("file"))
    attacher = UploaderWithCustomMetadata::FileAttachment.new
    attacher.attach_temporary_file_from_reference(Gemma::TemporaryFileReference.new(cached.storage_location, "temporary"))

    attacher.attached_file.try(&.metadata.custom_metadata["custom"]?).should eq("value")
  end

  it "adds nothing in the base uploader" do
    Gemma.upload_to_storage_named("permanent", fakeio("file")).metadata.custom_metadata.should be_empty
  end
end
