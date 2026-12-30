require "file_utils"
require "./fake_io"

# Builders shared by the specs. Each returns a fresh object, so examples never
# share state through them.

SPEC_SUPPORT_DIRECTORY = File.expand_path(__DIR__)

def fakeio(content : String = "file", filename : String? = nil, content_type : String? = nil) : FakeIO
  FakeIO.new(content, filename: filename, content_type: content_type)
end

# Writes *content* to a new temporary file and returns it opened for reading.
def tempfile(content : String, basename : String = "") : File
  path = File.tempfile(basename, &.print(content)).path
  File.open(path)
end

def image(basename : String = "300x300.png") : File
  File.open(File.join(SPEC_SUPPORT_DIRECTORY, basename))
end

def uploader(storage_name : String = "permanent") : Gemma::Uploader
  Gemma::Uploader.new(storage_name)
end

def memory_storage(storage_name : String) : Gemma::Storage::Memory
  storage = Gemma.find_storage_named(storage_name)
  return storage if storage.is_a?(Gemma::Storage::Memory)

  raise "storage #{storage_name.inspect} is not a Memory storage"
end

# Points every spec storage at a fresh `Memory` storage.
def reset_storages : Nil
  Gemma.configure do |config|
    config.temporary_storage = Gemma::Storage::Memory.new
    config.permanent_storage = Gemma::Storage::Memory.new
    {"other_cache", "other_store"}.each do |storage_name|
      config.register_additional_storage_named(storage_name, Gemma::Storage::Memory.new)
    end
  end
end

def file_permissions(path : String) : Int32
  File.info(path).permissions.value.to_i32
end

# Returns a new, empty directory under the system temp directory.
def temporary_root : String
  File.join(Dir.tempdir, "gemma-spec-#{Random::Secure.hex(8)}")
end

# The bytes of a fixture under `spec/support/fixtures`.
def fixture_bytes(basename : String) : Bytes
  File.read(File.join(SPEC_SUPPORT_DIRECTORY, "fixtures", basename)).to_slice
end

def fixture(basename : String) : File
  File.open(File.join(SPEC_SUPPORT_DIRECTORY, "fixtures", basename))
end
