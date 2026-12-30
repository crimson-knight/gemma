require "../spec_helper"

# Reads like a socket or request body: forward only.
private class ForwardOnlyIO < IO
  def initialize(content : String)
    @source = IO::Memory.new(content)
  end

  def read(slice : Bytes) : Int32
    @source.read(slice)
  end

  def write(slice : Bytes) : NoReturn
    raise IO::Error.new("read-only")
  end

  def rewind
    raise IO::Error.new("ForwardOnlyIO cannot rewind")
  end

  def seek(offset, whence : IO::Seek = IO::Seek::Set)
    raise IO::Error.new("ForwardOnlyIO cannot seek")
  end
end

private class FiveMegabyteUploader < Gemma::Uploader
  def maximum_file_size_in_bytes : UInt64?
    5_000_000_u64
  end
end

# The shape of `Amber::Router::File`.
private record MultipartPart, file : File, filename : String?, headers : HTTP::Headers

private record StreamPart, file : IO, filename : String?, headers : HTTP::Headers

describe "Gemma.upload_to_storage_named" do
  before_each { reset_storages }

  it "stores unnamed bytes from the start and keeps the file for an empty field" do
    attachment = Gemma::FileAttachment.new
    {nil, "", " "}.each do |filename|
      file = tempfile("payload")
      empty = tempfile("")
      begin
        part = MultipartPart.new(file, filename, HTTP::Headers.new)
        file.read_byte
        Gemma::FileAttachment.empty_form_field?(part).should be_false
        file.pos.should eq(0)
        attachment.attach_new_upload(part)
        draft = attachment.attached_file!
        draft.open_for_reading(&.gets_to_end).should eq("payload")
        draft.original_filename.should be_nil
        attachment.attach_new_upload(MultipartPart.new(empty, filename, HTTP::Headers.new)).should eq(draft)
        empty.pos.should eq(0)
      ensure
        Gemma.remove_temporary_file(file)
        Gemma.remove_temporary_file(empty)
      end
    end
  end

  {nil, " "}.each do |filename|
    it "keeps every pipe byte for filename #{filename.inspect}" do
      IO.pipe do |reader, writer|
        writer.print("first\0last")
        writer.close
        part = StreamPart.new(reader, filename, HTTP::Headers.new)
        Gemma::FileAttachment.empty_form_field?(part).should be_false
        attachment = Gemma::FileAttachment.new
        attachment.attach_new_upload(part)
        attachment.attached_file!.open_for_reading(&.gets_to_end).should eq("first\0last")
      end
    end
  end

  it "treats even an empty forward-only part as a file" do
    part = StreamPart.new(ForwardOnlyIO.new(""), nil, HTTP::Headers.new)
    Gemma::FileAttachment.empty_form_field?(part).should be_false
  end

  it "records size and MIME type read from the bytes" do
    uploaded_file = uploader.upload_file(image)

    uploaded_file.size_in_bytes.should eq(File.size(File.join(SPEC_SUPPORT_DIRECTORY, "300x300.png")))
    uploaded_file.mime_type.should eq("image/png")
    uploaded_file.original_filename.should eq("300x300.png")
  end

  it "streams a forward-only IO without rewinding it" do
    content = "x" * (Gemma::NUMBER_OF_BYTES_READ_TO_DETECT_THE_FILE_TYPE + 10_000)
    uploaded_file = uploader.upload_file(ForwardOnlyIO.new(content))

    uploaded_file.size_in_bytes.should eq(content.bytesize)
    uploaded_file.open_for_reading(&.gets_to_end).should eq(content)
  end

  it "leaves the caller's file open" do
    file = image
    uploader.upload_file(file)

    file.closed?.should be_false
  end

  context "with a size limit" do
    it "refuses a 6 MB upload past a 5,000,000-byte limit and stores nothing" do
      six_megabytes = IO::Memory.new(Bytes.new(6_000_000, 0x61_u8))

      expect_raises(Gemma::FileExceedsMaximumSizeError, "the file is larger than the 5000000-byte limit") do
        FiveMegabyteUploader.new("permanent").upload_file(six_megabytes)
      end

      memory_storage("permanent").contents_by_storage_location.should be_empty
    end

    it "accepts an upload at the limit" do
      FiveMegabyteUploader.new("permanent").upload_file(IO::Memory.new(Bytes.new(5_000_000))).size_in_bytes.should eq(5_000_000)
    end

    it "keeps the existing file when a replacement is too large" do
      original = uploader.upload_file(fakeio("12345"))

      expect_raises(Gemma::FileExceedsMaximumSizeError, "the file is larger than the 5-byte limit") do
        uploader.upload_file(fakeio("123456"), storage_location: original.storage_location, maximum_file_size_in_bytes: 5_u64)
      end

      original.open_for_reading(&.gets_to_end).should eq("12345")
    end

    it "keeps the existing file on FileSystem, where the bytes stream to disk" do
      with_file_system_storages do |_root|
        original = uploader.upload_file(fakeio("12345"))

        expect_raises(Gemma::FileExceedsMaximumSizeError, "the file is larger than the 1000000-byte limit") do
          uploader.upload_file(IO::Memory.new("x" * 2_000_000), storage_location: original.storage_location, maximum_file_size_in_bytes: 1_000_000_i64)
        end

        original.open_for_reading(&.gets_to_end).should eq("12345")
        storage = original.storage_holding_this_file
        raise "expected a FileSystem storage" unless storage.is_a?(Gemma::Storage::FileSystem)
        Dir.children(File.dirname(storage.absolute_path_of_file_at(original.storage_location))).should eq([original.storage_location])
      end
    end

    it "takes a limit per call" do
      expect_raises(Gemma::FileExceedsMaximumSizeError, "the file is larger than the 4-byte limit") do
        uploader.upload_file(fakeio("12345"), maximum_file_size_in_bytes: 4_u64)
      end
    end

    it "applies to promotion from another storage" do
      cached = uploader("temporary").upload_file(fakeio("12345"))

      expect_raises(Gemma::FileExceedsMaximumSizeError, "the file is larger than the 4-byte limit") do
        uploader("permanent").upload_file(cached, maximum_file_size_in_bytes: 4_u64)
      end
      memory_storage("permanent").contents_by_storage_location.should be_empty
    end
  end

  context "copying an StoredFile" do
    it "reads the type from the bytes, not from the source's metadata" do
      cached = uploader("temporary").upload_file(fakeio("plain text"))
      forged = Gemma::StoredFile.new(cached.storage_location, "temporary", Gemma::FileMetadata.new(original_filename: "a.png", mime_type: "image/png", size_in_bytes: 1_u64))

      stored = uploader("permanent").upload_file(forged)

      stored.mime_type.should eq("text/plain")
      stored.size_in_bytes.should eq("plain text".bytesize)
      stored.storage_location.should end_with(".txt")
      stored.original_filename.should eq("a.png")
    end
  end

  context "with caller metadata" do
    it "keeps custom fields and the filename" do
      uploaded_file = uploader.upload_file(fakeio("file"), custom_metadata: {"album" => "trips", "filename" => "../a.txt"})

      uploaded_file.metadata.custom_metadata["album"].should eq("trips")
      uploaded_file.original_filename.should eq("a.txt")
    end

    it "cannot set size, MIME type or dimensions" do
      uploaded_file = uploader.upload_file(fakeio("file"), custom_metadata: {"size" => "1", "mime_type" => "image/png", "width" => "9"})

      uploaded_file.size_in_bytes.should eq(4)
      uploaded_file.mime_type.should eq("text/plain")
      uploaded_file.width_in_pixels.should be_nil
      uploaded_file.metadata.custom_metadata.should be_empty
    end

    it "records the declared Content-Type without using it" do
      uploaded_file = uploader.upload_file(fakeio("file", content_type: "image/png"))

      uploaded_file.mime_type.should eq("text/plain")
      uploaded_file.metadata.custom_metadata["declared_content_type"].should eq("image/png")
    end
  end

  context "generating a location" do
    it "uses 32 hex characters and the client's extension when it fits the type" do
      uploader.upload_file(fakeio("file", filename: "notes.TXT")).storage_location.should match(/\A[0-9a-f]{32}\.txt\z/)
      uploader.upload_file(image("320x180.jpg"), original_filename: "photo.jpeg").storage_location.should match(/\A[0-9a-f]{32}\.jpeg\z/)
    end

    it "uses the detected type's extension when the client's does not fit" do
      uploader.upload_file(fakeio("<script>alert(1)</script>", filename: "page.html")).storage_location.should match(/\A[0-9a-f]{32}\.txt\z/)
      uploader.upload_file(image, original_filename: "photo.gif").storage_location.should match(/\A[0-9a-f]{32}\.png\z/)
    end

    it "uses no extension for an unknown type" do
      uploader.upload_file(fakeio("\u0000\u0001", filename: "x.html")).storage_location.should match(/\A[0-9a-f]{32}\z/)
    end

    it "uses a given location" do
      uploader.upload_file(fakeio, storage_location: "a/b.txt").storage_location.should eq("a/b.txt")
    end
  end

  context "given a multipart part" do
    it "takes the client's filename and Content-Type from the part" do
      headers = HTTP::Headers{"Content-Type" => "text/plain; charset=utf-8"}
      part = MultipartPart.new(tempfile("hello", "amber-upload"), "../notes.txt", headers)

      uploaded_file = uploader.upload_file(part)

      uploaded_file.original_filename.should eq("notes.txt")
      uploaded_file.metadata.custom_metadata["declared_content_type"].should eq("text/plain")
      uploaded_file.storage_location.should end_with(".txt")
    end
  end
end
