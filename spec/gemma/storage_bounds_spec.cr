require "../spec_helper"

describe "storage bounds" do
  before_each { reset_storages }

  it "validates all operations before reaching a remote object or reading the body" do
    client = Gemma::Storage::S3::Client.new("us-east-2", "test", "test")
    with_file_system_storages do |root|
      disk = Gemma::Storage::FileSystem.new(root)
      {disk, Gemma::Storage::Memory.new, Gemma::Storage::S3.new("test", client)}.each do |storage|
        {"../outside.txt", "a/../../outside.txt", "/etc/hosts", "", ".", "..", "a/..", "a/\0b"}.each do |location|
          message = if location.empty? || location.starts_with?("/") || location.includes?('\0')
                      "location #{location.inspect} is not a relative path"
                    else
                      "location #{location.inspect} resolves outside the storage directory"
                    end
          body = IO::Memory.new("abc")
          expect_raises(Gemma::InvalidStorageLocationError, message) { storage.write_file(body, location) }
          body.pos.should eq(0)
          expect_raises(Gemma::InvalidStorageLocationError, message) { storage.open_file_for_reading(location) }
          expect_raises(Gemma::InvalidStorageLocationError, message) { storage.does_file_exist_at?(location) }
          expect_raises(Gemma::InvalidStorageLocationError, message) { storage.delete_file_at(location) }
          expect_raises(Gemma::InvalidStorageLocationError, message) { storage.url_of_file_at(location) }
        end
      end
    end
  end

  it "counts the sample once across the streaming boundary, including a maximum limit" do
    limit = Gemma::NUMBER_OF_BYTES_READ_TO_DETECT_THE_FILE_TYPE.to_u64
    source = IO::Memory.new("a" * (limit.to_i + 2))
    expect_raises(Gemma::FileExceedsMaximumSizeError, "the file is larger than the #{limit}-byte limit") do
      Gemma.upload_to_temporary_storage(source, maximum_file_size_in_bytes: limit)
    end
    source.pos.should eq(limit + 1)
    memory_storage("temporary").contents_by_storage_location.should be_empty
    source.rewind
    file = Gemma.upload_to_temporary_storage(source, maximum_file_size_in_bytes: UInt64::MAX)
    file.size_in_bytes.should eq(limit + 2)
    file.open_for_reading(&.gets_to_end.bytesize).should eq(limit + 2)
  end

  it "checks fractional times before truncating" do
    client = Gemma::Storage::S3::Client.new("us-east-2", "test", "test")
    storage = Gemma::Storage::S3.new("test", client)
    {0.999, 604_800.001, 7.days + 1.nanosecond, 1.second - 1.nanosecond}.each do |duration|
      description = duration.is_a?(Time::Span) ? "presigned URL expiry" : "expires_in"
      expect_raises(ArgumentError, "#{description} must be 1 to 604800 seconds, got #{duration}") { storage.url_of_file_at("file", expires_in: duration) }
    end
  end
end
