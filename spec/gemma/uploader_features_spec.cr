require "../spec_helper"
require "../../src/gemma/uploader_features/record_image_dimensions"

private SNIPPET_PREFIX = <<-CRYSTAL
  require "gemma"
  require "gemma/uploader_features/record_image_dimensions"

  CRYSTAL

private class PluginsSpecUploader < Gemma::Uploader
  include Gemma::UploaderFeatures::RecordImageDimensions
end

describe "Gemma plugins" do
  before_each { reset_storages }

  it "are modules an uploader subclass includes" do
    PluginsSpecUploader.new("permanent").is_a?(Gemma::UploaderFeatures::RecordImageDimensions).should be_true
    Gemma::Uploader.new("permanent").is_a?(Gemma::UploaderFeatures::RecordImageDimensions).should be_false
  end

  it "give each uploader its own attacher" do
    PluginsSpecUploader::FileAttachment.uploader_for_attached_files.should eq(PluginsSpecUploader)
    Gemma::FileAttachment.uploader_for_attached_files.should eq(Gemma::Uploader)

    attacher = PluginsSpecUploader::FileAttachment.new
    attacher.attach_new_upload(image)
    attacher.move_attached_file_to_permanent_storage
    attacher.attached_file.try(&.width_in_pixels).should eq(300)
  end

  describe "uploader configuration" do
    it "includes the module that reads dimensions" do
      result = SnippetCompiler.check(SNIPPET_PREFIX + <<-CRYSTAL)
        class AvatarUploader < Gemma::Uploader
          include Gemma::UploaderFeatures::RecordImageDimensions
        end

        AvatarUploader.read_dimensions_in_pixels_of(IO::Memory.new)
        CRYSTAL

      result.succeeded?.should be_true, result.summary
    end

    it "accepts a custom metadata reader" do
      result = SnippetCompiler.check(SNIPPET_PREFIX + <<-CRYSTAL)
        class DocumentUploader < Gemma::Uploader
          def read_custom_metadata_from(first_bytes_of_file : IO, metadata : Gemma::FileMetadata) : Hash(String, String)
            {"type" => metadata.mime_type || "unknown"}
          end
        end

        DocumentUploader.upload_to_storage_named("temporary", IO::Memory.new)
        CRYSTAL

      result.succeeded?.should be_true, result.summary
    end

    it "uses included features immediately" do
      result = SnippetCompiler.check(SNIPPET_PREFIX + <<-CRYSTAL)
        class DocumentUploader < Gemma::Uploader
          include Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool
        end

        DocumentUploader.detect_mime_type_of(IO::Memory.new)
        CRYSTAL

      result.succeeded?.should be_true, result.summary
    end

    it "loads the built-in database column representation" do
      result = SnippetCompiler.check(SNIPPET_PREFIX + <<-CRYSTAL)
        class DocumentUploader < Gemma::Uploader
        end

        DocumentUploader::FileAttachment.load_from_database_column(nil).json_for_database_column
        CRYSTAL

      result.succeeded?.should be_true, result.summary
    end
  end
end
