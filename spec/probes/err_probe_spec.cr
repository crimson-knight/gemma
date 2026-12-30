require "../spec_helper"
require "../../src/gemma/uploader_features/detect_mime_type_with_chosen_tool"

private class ErrProbeFileCommandUploader < Gemma::Uploader
  include Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool

  def self.tool_used_to_detect_mime_type : Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool::MimeTypeTool
    Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool::MimeTypeTool::FileCommand
  end
end

# Runs the block with an empty PATH, so no external command can be found.
private def without_executables(&)
  original_path = ENV["PATH"]?
  ENV["PATH"] = ""
  begin
    yield
  ensure
    ENV["PATH"] = original_path
  end
end

# followup-10-evidence/err_probe.cr: stdlib errors escaped where Gemma
# promised its own.
describe "err probe" do
  it "raises Gemma::FileNotFoundInStorageError when FileSystem#open_file_for_reading misses" do
    root = temporary_root
    begin
      storage = Gemma::Storage::FileSystem.new(root)
      error = expect_raises(Gemma::FileNotFoundInStorageError, %(file "missing" not found on storage)) { storage.open_file_for_reading("missing") }
      error.cause.should be_a(File::NotFoundError)
    ensure
      FileUtils.rm_rf(root)
    end
  end

  it "raises Gemma::FileAnalysisCommandNotInstalledError when an analyzer's command is not installed" do
    without_executables do
      error = expect_raises(Gemma::FileAnalysisCommandNotInstalledError, "file command is not installed") do
        ErrProbeFileCommandUploader.detect_mime_type_of(fakeio("text"))
      end
      error.cause.should be_a(File::NotFoundError)
    end
  end

  it "raises Gemma::Error for a storage that is not registered" do
    expect_raises(Gemma::StorageNotConfiguredError, %(storage "nope" isn't registered)) do
      Gemma::StoredFile.new("x", "nope").url
    end
  end
end
