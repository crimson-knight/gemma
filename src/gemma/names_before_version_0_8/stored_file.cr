# Compatibility through the 0.x series. Remove in 1.0.0.
module Gemma
  @[Deprecated("Use `StoredFile` instead")]
  alias UploadedFile = StoredFile
  @[Deprecated("Use `FileMetadata` instead")]
  alias Metadata = FileMetadata

  struct StoredFile
    @[Deprecated("Use `storage_location` instead")]
    def id : String
      storage_location
    end

    @[Deprecated("Use `storage_name` instead")]
    def storage_key : String
      storage_name
    end

    @[Deprecated("Use `size_in_bytes` instead")]
    def size : UInt64?
      size_in_bytes
    end

    @[Deprecated("Use `mime_type` instead")]
    def content_type : String?
      mime_type
    end

    @[Deprecated("Use `width_in_pixels` instead")]
    def width : UInt32?
      width_in_pixels
    end

    @[Deprecated("Use `height_in_pixels` instead")]
    def height : UInt32?
      height_in_pixels
    end

    @[Deprecated("Use `dimensions_in_pixels` instead")]
    def dimensions : {UInt32, UInt32}?
      dimensions_in_pixels
    end

    @[Deprecated("Use `filename_extension` instead")]
    def extension : String?
      filename_extension
    end

    @[Deprecated("Use `open_for_reading` instead")]
    def open : IO
      open_for_reading
    end

    @[Deprecated("Use `download_to_temporary_file` instead")]
    def download : File
      download_to_temporary_file
    end

    @[Deprecated("Use `exists_in_storage?` instead")]
    def exists? : Bool
      exists_in_storage?
    end

    @[Deprecated("Use `delete_from_storage` instead")]
    def delete : Nil
      delete_from_storage
    end

    @[Deprecated("Use `storage_holding_this_file` instead")]
    def storage : Storage::Base
      storage_holding_this_file
    end

    @[Deprecated("Use `Gemma::Uploader.new(storage_name)` instead")]
    def uploader : Gemma::Uploader
      uploader_for_this_storage
    end

    @[Deprecated("Use `open_for_reading` instead")]
    def open(& : IO -> T) : T forall T
      open_for_reading { |io| yield io }
    end

    @[Deprecated("Use `download_to_temporary_file` instead")]
    def download(& : File -> T) : T forall T
      download_to_temporary_file { |file| yield file }
    end

    @[Deprecated("Use `copy_contents_to` instead")]
    def stream(destination : IO) : Nil
      copy_contents_to(destination)
    end

    @[Deprecated("Use `replace_contents_with` instead")]
    def replace(io : IO) : StoredFile
      replace_contents_with(io)
    end

    @[Deprecated("Use `storage_name:` instead")]
    def self.new(id : String, *, storage_key : String, metadata : FileMetadata = FileMetadata.new) : self
      new(id, storage_key, metadata)
    end

    @[Deprecated("Use `storage_location:` instead")]
    def self.new(*, id : String, storage_name : String, metadata : FileMetadata = FileMetadata.new) : self
      new(id, storage_name, metadata)
    end
  end

  struct FileMetadata
    # Signed arguments from existing callers are checked before conversion.
    # :nodoc:
    @[Deprecated("Use `UInt64 for size_in_bytes and UInt32 for pixel dimensions` instead")]
    def self.new(original_filename : String? = nil, size_in_bytes : (Int64 | UInt64)? = nil, mime_type : String? = nil, width_in_pixels : (Int32 | UInt32)? = nil, height_in_pixels : (Int32 | UInt32)? = nil, custom_metadata : Hash(String, String) = Hash(String, String).new) : self
      raise ArgumentError.new("size_in_bytes must be nonnegative") if size_in_bytes && size_in_bytes < 0
      raise ArgumentError.new("width_in_pixels must be nonnegative") if width_in_pixels && width_in_pixels < 0
      raise ArgumentError.new("height_in_pixels must be nonnegative") if height_in_pixels && height_in_pixels < 0
      new(original_filename, size_in_bytes.try(&.to_u64), mime_type, width_in_pixels.try(&.to_u32), height_in_pixels.try(&.to_u32), custom_metadata)
    end

    @[Deprecated("Use `LIST_OF_KEYS_READ_FROM_THE_FILE` instead")]
    BUILT_IN_KEYS = LIST_OF_KEYS_READ_FROM_THE_FILE
    @[Deprecated("Use `original_filename` instead")]
    def filename : String?
      original_filename
    end

    @[Deprecated("Use `size_in_bytes` instead")]
    def size : UInt64?
      size_in_bytes
    end

    @[Deprecated("Use `width_in_pixels` instead")]
    def width : UInt32?
      width_in_pixels
    end

    @[Deprecated("Use `height_in_pixels` instead")]
    def height : UInt32?
      height_in_pixels
    end

    @[Deprecated("Use `dimensions_in_pixels` instead")]
    def dimensions : {UInt32, UInt32}?
      dimensions_in_pixels
    end

    @[Deprecated("Use `custom_metadata` instead")]
    def extra : Hash(String, String)
      custom_metadata
    end

    @[Deprecated("Use `original_filename:` instead")]
    def self.new(*, filename : String?, size : Int64? = nil, width : Int32? = nil, height : Int32? = nil, extra : Hash(String, String) = Hash(String, String).new, mime_type : String? = nil) : self
      new(original_filename: filename, size_in_bytes: size, width_in_pixels: width, height_in_pixels: height, custom_metadata: extra, mime_type: mime_type)
    end

    @[Deprecated("Use `size_in_bytes:` instead")]
    def self.new(*, size : Int64?, width : Int32? = nil, height : Int32? = nil, extra : Hash(String, String) = Hash(String, String).new, mime_type : String? = nil) : self
      new(size_in_bytes: size, width_in_pixels: width, height_in_pixels: height, custom_metadata: extra, mime_type: mime_type)
    end

    @[Deprecated("Use `width_in_pixels:` instead")]
    def self.new(*, width : Int32?, height : Int32? = nil, extra : Hash(String, String) = Hash(String, String).new, mime_type : String? = nil) : self
      new(width_in_pixels: width, height_in_pixels: height, custom_metadata: extra, mime_type: mime_type)
    end

    @[Deprecated("Use `height_in_pixels:` instead")]
    def self.new(*, height : Int32?, extra : Hash(String, String) = Hash(String, String).new, mime_type : String? = nil) : self
      new(height_in_pixels: height, custom_metadata: extra, mime_type: mime_type)
    end

    @[Deprecated("Use `custom_metadata:` instead")]
    def self.new(*, extra : Hash(String, String), mime_type : String? = nil) : self
      new(custom_metadata: extra, mime_type: mime_type)
    end

    @[Deprecated("Use `original_filename=` instead")]
    def filename=(value : String?) : String?
      self.original_filename = value
    end

    @[Deprecated("Use `size_in_bytes=` instead")]
    def size=(value : Int64?) : UInt64?
      raise ArgumentError.new("size_in_bytes must be nonnegative") if value && value < 0
      self.size_in_bytes = value.try(&.to_u64)
    end

    @[Deprecated("Use `width_in_pixels=` instead")]
    def width=(value : Int32?) : UInt32?
      raise ArgumentError.new("width_in_pixels must be nonnegative") if value && value < 0
      self.width_in_pixels = value.try(&.to_u32)
    end

    @[Deprecated("Use `height_in_pixels=` instead")]
    def height=(value : Int32?) : UInt32?
      raise ArgumentError.new("height_in_pixels must be nonnegative") if value && value < 0
      self.height_in_pixels = value.try(&.to_u32)
    end

    @[Deprecated("Use `custom_metadata=` instead")]
    def extra=(value : Hash(String, String)) : Hash(String, String)
      self.custom_metadata = value
    end
  end
end
