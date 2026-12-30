require "json"
require "yaml"
require "./file_metadata"

module Gemma
  # A file Gemma stored: where it is (`storage_location` on the storage named
  # `storage_name`) and what Gemma knows about it (`metadata`). It is a
  # plain value; opening it returns a new IO each time, which the caller
  # closes (or use the block forms).
  #
  # Its JSON is the shape Gemma has always stored:
  # `{"id": "...", "storage_key": "permanent", "metadata": {...}}`.
  struct StoredFile
    include JSON::Serializable
    include YAML::Serializable

    @[JSON::Field(key: "id")]
    @[YAML::Field(key: "id")]
    getter storage_location : String
    @[JSON::Field(key: "storage_key")]
    @[YAML::Field(key: "storage_key")]
    getter storage_name : String
    # Grant may write every field on an unrelated update. Only the converter
    # reads this source text. A changed attachment uses a fresh JSON snapshot.
    # :nodoc:
    @[JSON::Field(ignore: true)]
    @[YAML::Field(ignore: true)]
    getter original_column_text : String?

    # :nodoc:
    def with_original_column_text(json : String) : self
      @original_column_text = json
      self
    end

    # :nodoc:
    @[JSON::Field(ignore: true)]
    @[YAML::Field(ignore: true)]
    getter original_list_column_text : String?

    # :nodoc:
    def with_original_list_column_text(json : String) : self
      @original_list_column_text = json
      self
    end

    getter metadata : FileMetadata = FileMetadata.new

    def initialize(@storage_location : String, @storage_name : String, @metadata : FileMetadata = FileMetadata.new)
      after_initialize
    end

    private def after_initialize : Nil
      @storage_name = Settings.canonical_storage_name(@storage_name)
    end

    # Size in bytes, counted while the file was stored.
    def size_in_bytes : UInt64?
      metadata.size_in_bytes
    end

    # MIME type detected from the file's content.
    def mime_type : String?
      metadata.mime_type
    end

    # Image width_in_pixels in pixels, read from the file's header (with the
    # `RecordImageDimensions` plugin).
    def width_in_pixels : UInt32?
      metadata.width_in_pixels
    end

    # Image height_in_pixels in pixels, read from the file's header.
    def height_in_pixels : UInt32?
      metadata.height_in_pixels
    end

    # `{width_in_pixels, height_in_pixels}` when both are known.
    def dimensions_in_pixels : {UInt32, UInt32}?
      metadata.dimensions_in_pixels
    end

    # The client's original filename, sanitized.
    def original_filename : String?
      metadata.original_filename
    end

    # The lowercase filename_extension of the location, or else of the original filename.
    def filename_extension : String?
      result = File.extname(storage_location)[1..-1]?
      if !result && (original_filename = self.original_filename)
        result = File.extname(original_filename)[1..-1]?
      end
      result.downcase if result && Filename.safe_extension?(result)
    end

    # Opens the file on its storage. The caller closes the returned IO.
    def open_for_reading : IO
      storage_holding_this_file.open_file_for_reading(storage_location)
    end

    # Opens the file, yields the IO, and closes it after the block.
    #
    # ```
    # uploaded_file.open_for_reading(&.gets_to_end) # => "..."
    # ```
    def open_for_reading(& : IO -> T) : T forall T
      io = open_for_reading
      begin
        yield io
      ensure
        io.close
      end
    end

    # Streams the file into a new tempfile and returns it rewound. The caller
    # owns the tempfile and deletes it; if streaming fails, it is deleted
    # here.
    def download_to_temporary_file : File
      suffix = filename_extension.try { |found| ".#{found}" }
      tempfile = File.tempfile("gemma", suffix)
      begin
        copy_contents_to(tempfile)
        tempfile.rewind
      rescue error
        Gemma.remove_temporary_file(tempfile)
        raise error
      end
      tempfile
    end

    # Downloads the file to a tempfile, yields it, and closes and deletes it
    # after the block.
    def download_to_temporary_file(& : File -> T) : T forall T
      tempfile = download_to_temporary_file
      begin
        yield tempfile
      ensure
        Gemma.remove_temporary_file(tempfile)
      end
    end

    # Copies the file's content into *destination*.
    def copy_contents_to(io : IO) : Nil
      open_for_reading { |source| IO.copy(source, io) }
    end

    # The storage's URL for the file; options go to the storage.
    def url(**options) : String
      storage_holding_this_file.url_of_file_at(storage_location, **options)
    end

    def exists_in_storage? : Bool
      storage_holding_this_file.does_file_exist_at?(storage_location)
    end

    # Uploads *io* to this file's location, overwriting its bytes, and
    # returns the new file with metadata read from the new bytes.
    #
    # This works below the Grant layer: a record that holds this file keeps
    # the old size_in_bytes, type and dimensions_in_pixels in its column, and its validators
    # see those. To change a record's attachment, assign the new upload to
    # the record (`user.avatar = io`) and save; that stores the bytes under
    # a new storage_location, re-runs the validators, and deletes the old file after the
    # commit.
    def replace_contents_with(io : IO) : StoredFile
      uploader_for_this_storage.upload_file(io, storage_location: storage_location)
    end

    def delete_from_storage : Nil
      storage_holding_this_file.delete_attached_location(storage_location)
    end

    # A base uploader_for_this_storage for this file's storage.
    private def uploader_for_this_storage : Gemma::Uploader
      Gemma::Uploader.new(storage_name)
    end

    def storage_holding_this_file : Gemma::Storage::Base
      Gemma.find_storage_named(storage_name)
    end

    # Two uploaded files are equal when they name the same file: the same storage_location
    # on the same storage.
    def_hash storage_name, storage_location

    def ==(other : StoredFile) : Bool
      storage_location == other.storage_location && storage_name == other.storage_name
    end
  end
end
