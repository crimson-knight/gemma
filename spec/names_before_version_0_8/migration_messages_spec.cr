require "../spec_helper"

describe "migration diagnostics for APIs that cannot be forwarded" do
  {
    "load_plugin Gemma::Plugins::StoreDimensions"    => "include Gemma::UploaderFeatures::RecordImageDimensions",
    "load_plugin Gemma::Plugins::DetermineMimeType"  => "include Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool",
    "load_plugin Gemma::Plugins::AddMetadata"        => "def read_custom_metadata_from(first_bytes_of_file : IO, metadata : Gemma::FileMetadata)",
    "finalize_plugins!"                              => "Delete the call",
    "include Gemma::Plugins::Column"                 => "FileAttachment.load_from_database_column",
    "include Gemma::Plugins::AddMetadata"            => "read_custom_metadata_from",
    "extend Gemma::FileAttachment::ClassMethods"     => "Use a subclass of Gemma::FileAttachment",
    "include Gemma::FileAttachment::InstanceMethods" => "Use a subclass of Gemma::FileAttachment",
  }.each do |declaration, replacement|
    it "explains how to migrate #{declaration}" do
      result = SnippetCompiler.check <<-CRYSTAL
        require "gemma"
        class PreviousUploader < Gemma::Uploader
          #{declaration}
        end
        CRYSTAL
      result.exit_code.should eq(1), result.summary
      result.output.should contain(replacement)
    end
  end
end
