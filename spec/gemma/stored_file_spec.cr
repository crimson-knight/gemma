require "../spec_helper"

private def cached_file(id : String = "foo", filename : String? = nil, mime_type : String? = nil, size : UInt64? = nil) : Gemma::StoredFile
  Gemma::StoredFile.new(id, "temporary", Gemma::FileMetadata.new(original_filename: filename, mime_type: mime_type, size_in_bytes: size))
end

describe Gemma::StoredFile do
  before_each { reset_storages }

  describe "#initialize" do
    it "starts with empty metadata" do
      metadata = Gemma::StoredFile.new("foo", "temporary").metadata

      metadata.size_in_bytes.should be_nil
      metadata.custom_metadata.should be_empty
    end
  end

  describe "#original_filename" do
    it "returns nil without a filename in metadata" do
      cached_file.original_filename.should be_nil
    end

    it "returns the filename from metadata" do
      cached_file(filename: "foo.jpg").original_filename.should eq("foo.jpg")
    end
  end

  describe "#filename_extension" do
    it "reads the extension from the id" do
      cached_file(id: "foo.jpg").filename_extension.should eq("jpg")
    end

    it "is nil when the id has no extension" do
      cached_file(id: "foo").filename_extension.should be_nil
    end

    it "reads the extension from the filename in metadata" do
      cached_file(filename: "foo.jpg").filename_extension.should eq("jpg")
    end

    it "is nil when the filename in metadata has no extension" do
      cached_file(filename: "foo").filename_extension.should be_nil
    end

    it "prefers the extension from the id over the one from the filename" do
      cached_file(id: "foo.jpg", filename: "foo.png").filename_extension.should eq("jpg")
    end

    it "downcases an uppercase extension" do
      cached_file(id: "foo.JPG").filename_extension.should eq("jpg")
      cached_file(filename: "foo.PNG").filename_extension.should eq("png")
    end
  end

  describe "#size_in_bytes and #mime_type" do
    it "read the metadata" do
      file = cached_file(size: 50_u64, mime_type: "image/jpeg")

      file.size_in_bytes.should eq(50)
      file.mime_type.should eq("image/jpeg")
      file.mime_type.should eq("image/jpeg")
    end

    it "are nil when unknown" do
      cached_file.size_in_bytes.should be_nil
      cached_file.mime_type.should be_nil
    end
  end

  describe "#width, #height and #dimensions" do
    it "read the metadata" do
      file = Gemma::StoredFile.new("foo", "temporary", Gemma::FileMetadata.new(width_in_pixels: 300_u32, height_in_pixels: 200_u32))

      file.width_in_pixels.should eq(300)
      file.height_in_pixels.should eq(200)
      file.dimensions_in_pixels.should eq({300, 200})
    end

    it "have no dimensions when one side is unknown" do
      Gemma::StoredFile.new("foo", "temporary", Gemma::FileMetadata.new(width_in_pixels: 300_u32)).dimensions_in_pixels.should be_nil
    end
  end

  describe "#url" do
    it "delegates to the storage" do
      cached_file.url.should eq("memory://foo")
    end
  end

  describe "#exists_in_storage?" do
    it "delegates to the storage" do
      uploader.upload_file(fakeio).exists_in_storage?.should be_true
      cached_file.exists_in_storage?.should be_false
    end
  end

  describe "#open_for_reading" do
    it "returns a new IO each time, which the caller closes" do
      uploaded_file = uploader.upload_file(fakeio("file"))
      first = uploaded_file.open_for_reading
      second = uploaded_file.open_for_reading

      first.should_not be(second)
      first.gets_to_end.should eq("file")
      second.gets_to_end.should eq("file")
      first.close
      second.close
    end

    it "yields the IO, returns the block's value and closes the IO" do
      uploaded_file = uploader.upload_file(fakeio("file"))
      yielded_io = nil

      content = uploaded_file.open_for_reading do |io|
        yielded_io = io
        io.gets_to_end
      end

      content.should eq("file")
      yielded_io.try(&.closed?).should be_true
    end

    it "closes the IO when the block raises" do
      uploaded_file = uploader.upload_file(fakeio)
      yielded_io = nil

      expect_raises(IO::Error, "error occurred") do
        uploaded_file.open_for_reading do |io|
          yielded_io = io
          raise IO::Error.new("error occurred")
        end
      end

      yielded_io.try(&.closed?).should be_true
    end
  end

  describe "#download_to_temporary_file" do
    it "streams the content into an open, rewound tempfile" do
      downloaded = uploader.upload_file(fakeio("file")).download_to_temporary_file
      begin
        downloaded.closed?.should be_false
        downloaded.gets_to_end.should eq("file")
      ensure
        downloaded.delete
        downloaded.close
      end
    end

    it "uses the extension of the id" do
      downloaded = uploader.upload_file(fakeio, storage_location: "foo.jpg").download_to_temporary_file
      begin
        downloaded.path.should end_with(".jpg")
      ensure
        downloaded.delete
        downloaded.close
      end
    end

    it "with a block, returns the block's value and deletes the tempfile" do
      uploaded_file = uploader.upload_file(fakeio("file"))
      path = ""

      content = uploaded_file.download_to_temporary_file do |tempfile|
        path = tempfile.path
        tempfile.gets_to_end
      end

      content.should eq("file")
      File.exists?(path).should be_false
    end

    it "deletes the tempfile when streaming fails" do
      missing = Gemma::StoredFile.new("missing", "permanent")
      before = Dir.children(Dir.tempdir).count(&.starts_with?("gemma"))

      expect_raises(Gemma::FileNotFoundInStorageError, %(file "missing" not found on storage)) { missing.download_to_temporary_file }

      Dir.children(Dir.tempdir).count(&.starts_with?("gemma")).should eq(before)
    end
  end

  describe "#copy_contents_to" do
    it "copies the content into the destination" do
      destination = IO::Memory.new
      uploader.upload_file(fakeio("content")).copy_contents_to(destination)

      destination.to_s.should eq("content")
    end
  end

  describe "#replace_contents_with" do
    it "uploads another file to the same location" do
      uploaded_file = uploader.upload_file(fakeio("file"))
      replaced = uploaded_file.replace_contents_with(fakeio("replaced"))

      replaced.storage_location.should eq(uploaded_file.storage_location)
      replaced.open_for_reading(&.gets_to_end).should eq("replaced")
      replaced.size_in_bytes.should eq("replaced".bytesize)
    end
  end

  describe "#delete_from_storage" do
    it "delegates to the storage" do
      uploaded_file = uploader.upload_file(fakeio)
      uploaded_file.delete_from_storage

      uploaded_file.exists_in_storage?.should be_false
    end
  end

  describe "#==" do
    it "compares the id and the storage" do
      cached_file(id: "a", size: 1_u64).should eq(cached_file(id: "a", size: 2_u64))
      cached_file(id: "a").should_not eq(cached_file(id: "b"))
      cached_file(id: "a").should_not eq(Gemma::StoredFile.new("a", "permanent"))
    end
  end

  describe "JSON" do
    it "writes the shape Gemma has always stored" do
      metadata = Gemma::FileMetadata.new(original_filename: "a.png", size_in_bytes: 753_u64, mime_type: "image/png", width_in_pixels: 300_u32, height_in_pixels: 300_u32)
      metadata.custom_metadata["album"] = "trips"

      JSON.parse(Gemma::StoredFile.new("foo.png", "permanent", metadata).to_json).should eq(JSON.parse(<<-JSON))
        {"id": "foo.png", "storage_key": "permanent", "metadata":
          {"filename": "a.png", "size": 753, "mime_type": "image/png", "width": 300, "height": 300, "album": "trips"}}
        JSON
    end

    it "round-trips" do
      metadata = Gemma::FileMetadata.new(original_filename: "a.png", size_in_bytes: 753_u64, mime_type: "image/png", width_in_pixels: 300_u32, height_in_pixels: 300_u32)
      metadata.custom_metadata["album"] = "trips"
      file = Gemma::StoredFile.new("foo.png", "permanent", metadata)

      loaded = Gemma::StoredFile.from_json(file.to_json)

      loaded.should eq(file)
      loaded.metadata.should eq(metadata)
    end
  end
end
