require "../../spec_helper"
require "../../../src/gemma/uploader_features/detect_mime_type_with_chosen_tool"

class UploaderWithFileCommand < Gemma::Uploader
  include Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool

  def self.tool_used_to_detect_mime_type : Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool::MimeTypeTool
    Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool::MimeTypeTool::FileCommand
  end
end

class UploaderWithFilenameMime < Gemma::Uploader
  include Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool

  def self.tool_used_to_detect_mime_type : Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool::MimeTypeTool
    Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool::MimeTypeTool::FilenameExtension
  end
end

class UploaderWithDeclaredContentType < Gemma::Uploader
  include Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool

  def self.tool_used_to_detect_mime_type : Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool::MimeTypeTool
    Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool::MimeTypeTool::ContentTypeDeclaredByClient
  end
end

class UploaderWithDefaultMimeTool < Gemma::Uploader
  include Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool
end

describe Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool do
  before_each { reset_storages }

  context "with the default analyzer" do
    it "uses the built-in sniffer" do
      UploaderWithDefaultMimeTool.detect_mime_type_of(image).should eq("image/png")
      UploaderWithDefaultMimeTool.detect_mime_type_of(fakeio("", filename: "a.png")).should be_nil
    end
  end

  context "with the file analyzer" do
    it "determines the MIME type from the content" do
      UploaderWithFileCommand.detect_mime_type_of(image).should eq("image/png")
    end

    it "reads a non-file IO" do
      UploaderWithFileCommand.detect_mime_type_of(fakeio(image.gets_to_end)).should eq("image/png")
    end

    it "returns text/plain for text" do
      UploaderWithFileCommand.detect_mime_type_of(fakeio("a" * 1024)).should eq("text/plain")
    end

    it "returns nil for an empty IO" do
      UploaderWithFileCommand.detect_mime_type_of(fakeio("")).should be_nil
    end

    it "is used for uploads" do
      UploaderWithFileCommand.upload_to_storage_named("permanent", image).mime_type.should eq("image/png")
    end
  end

  context "with the mime analyzer" do
    it "uses the filename's extension for bytes the sniffer does not recognize" do
      UploaderWithFilenameMime.detect_mime_type_of(fakeio("\u0000\u0001", filename: "data.csv")).should eq("text/csv")
      UploaderWithFilenameMime.detect_mime_type_of(fakeio("", filename: "image.png")).should eq("image/png")
    end

    it "prefers the sniffed type when the bytes are recognized" do
      UploaderWithFilenameMime.detect_mime_type_of(fakeio(image.gets_to_end, filename: "photo.jpg")).should eq("image/png")
    end

    it "returns nil on an unknown extension or no filename" do
      UploaderWithFilenameMime.detect_mime_type_of(fakeio("\u0000", filename: "image.foo")).should be_nil
      UploaderWithFilenameMime.detect_mime_type_of(fakeio("\u0000")).should be_nil
    end

    it "never claims a type a browser runs" do
      UploaderWithFilenameMime.detect_mime_type_of(fakeio("\u0000<script>", filename: "page.html")).should eq("application/octet-stream")
    end
  end

  context "with the content type analyzer" do
    it "uses the declared Content-Type for bytes the sniffer does not recognize" do
      UploaderWithDeclaredContentType.detect_mime_type_of(fakeio("\u0000", content_type: "application/x-custom; charset=binary")).should eq("application/octet-stream")
    end

    it "prefers the sniffed type and refuses active content" do
      UploaderWithDeclaredContentType.detect_mime_type_of(fakeio("text", content_type: "image/png")).should eq("text/plain")
      UploaderWithDeclaredContentType.detect_mime_type_of(fakeio("\u0000", content_type: "image/svg+xml")).should eq("application/octet-stream")
    end

    it "reads the declared type from an upload" do
      uploaded = UploaderWithDeclaredContentType.upload_to_storage_named("permanent", fakeio("\u0000"), content_type_declared_by_client: "application/x-custom")

      uploaded.mime_type.should eq("application/octet-stream")
    end
  end
end
