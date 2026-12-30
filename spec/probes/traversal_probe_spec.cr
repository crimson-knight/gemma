require "../spec_helper"
require "../../src/gemma/uploader_features/detect_mime_type_with_chosen_tool"

# Reads MIME types from content with the `file` command, so the cached
# reference spec can tell "read from the stored bytes" apart from "missing".
class ContentMimeTypeUploader < Gemma::Uploader
  include Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool

  def self.tool_used_to_detect_mime_type : Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool::MimeTypeTool
    Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool::MimeTypeTool::FileCommand
  end
end

# followup-10-evidence/traversal_probe.cr: cached-file JSON from a client
# named an id outside the storage root, and Gemma read /etc/hosts through it.
describe "traversal probe" do
  it "refuses cached-file JSON whose id climbs out of the storage root" do
    with_file_system_storages do |_root|
      attacher = Gemma::FileAttachment.new
      climbing_id = "../" * 12 + "etc/hosts"

      expect_raises(Gemma::InvalidStorageLocationError, "#{climbing_id.inspect} is not a location Gemma generates") do
        attacher.attach_temporary_file_from_reference(%({"id":"#{climbing_id}","storage_key":"temporary","metadata":{}}))
      end
      attacher.attached_file.should be_nil
    end
  end

  it "takes size and MIME type from the cached file, not from the client's JSON" do
    with_file_system_storages do |_root|
      png_bytes = image.getb_to_end
      cached = ContentMimeTypeUploader.upload_to_storage_named("temporary", IO::Memory.new(png_bytes))
      attacher = ContentMimeTypeUploader::FileAttachment.new
      attacher.attach_temporary_file_from_reference(%({"id":"#{cached.storage_location}","storage_key":"temporary","metadata":{"size":1,"mime_type":"text/plain"}}))

      attached = attacher.attached_file || raise "setup: nothing attached"
      attached.size_in_bytes.should eq(png_bytes.size)
      attached.mime_type.should eq("image/png")
    end
  end
end
