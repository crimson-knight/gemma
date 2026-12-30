require "../grant_helper"

private record SubmittedFile, file : IO, filename : String?, headers : HTTP::Headers

private class ThreeByteUploader < Gemma::Uploader
  def maximum_file_size_in_bytes : UInt64?
    3_u64
  end
end

describe "upload fields" do
  before_each { reset_storages }

  it "keeps a saved photo and list through empty fields, then clears explicitly" do
    listing = IntegrationListing.new
    listing.photo = IO::Memory.new(fixture_bytes("small.png"))
    listing.list_of_documents = [fakeio("kept")]
    listing.save!
    photo = listing.photo || raise "Missing photo"
    document = listing.list_of_documents.first
    blank = SubmittedFile.new(IO::Memory.new, "", HTTP::Headers.new)
    listing.photo = blank
    listing.photo = "  "
    listing.list_of_documents = [blank]
    listing.add_document_file("")
    listing.has_photo_changed?.should be_false
    listing.have_documents_changed?.should be_false
    listing.save!
    listing.reload
    listing.photo.should eq(photo)
    listing.list_of_documents.should eq([document])
    listing.remove_photo
    listing.save!
    photo.exists_in_storage?.should be_false
    document.exists_in_storage?.should be_true
  end

  it "gives explicit fields priority and protects the filename and measured fields" do
    attachment = Gemma::FileAttachment.new
    attachment.upload_context.merge!({"place" => "park", "album" => "old", "filename" => "wrong", "size" => "90", "mime_type" => "image/png"})
    attachment.attach_new_upload(fakeio("abc", "real.txt"), custom_metadata: {"album" => "new", "size" => "7", "filename" => "other"})
    attachment.store_permanently_and_delete_replaced_file
    saved = attachment.attached_file!
    saved.metadata.custom_metadata.should eq({"place" => "park", "album" => "new"})
    saved.original_filename.should eq("real.txt")
    saved.size_in_bytes.should eq(3)
    saved.mime_type.should eq("text/plain")
  end

  it "checks the same limit on references, retaining a rejected reference for cleanup" do
    attachment = ThreeByteUploader::FileAttachment.new
    small = Gemma.upload_to_temporary_storage(fakeio("abc"))
    large = Gemma.upload_to_temporary_storage(fakeio("abcd"))
    attachment.attach_temporary_file_from_reference(small)
    expect_raises(Gemma::FileExceedsMaximumSizeError, "the file is larger than the 3-byte limit") do
      attachment.attach_temporary_file_from_reference(large.to_json)
    end
    attachment.attached_file.should eq(small)
    attachment.store_permanently_and_delete_replaced_file
    large.exists_in_storage?.should be_true
    small.exists_in_storage?.should be_true
  end
end
