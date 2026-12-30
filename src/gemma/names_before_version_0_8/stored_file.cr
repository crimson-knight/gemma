# Compatibility through the 0.x series. Remove in 1.0.0.
module Gemma
  @[Deprecated("Use `StoredFile` instead")]
  alias UploadedFile = StoredFile
  @[Deprecated("Use `FileMetadata` instead")]
  alias Metadata = FileMetadata

  struct StoredFile
    @[Deprecated("Use `storage_location` instead")]
    def id
      storage_location
    end

    @[Deprecated("Use `storage_name` instead")]
    def storage_key
      storage_name
    end

    @[Deprecated("Use `size_in_bytes` instead")]
    def size
      size_in_bytes
    end

    @[Deprecated("Use `mime_type` instead")]
    def content_type
      mime_type
    end

    @[Deprecated("Use `width_in_pixels` instead")]
    def width
      width_in_pixels
    end

    @[Deprecated("Use `height_in_pixels` instead")]
    def height
      height_in_pixels
    end

    @[Deprecated("Use `dimensions_in_pixels` instead")]
    def dimensions
      dimensions_in_pixels
    end

    @[Deprecated("Use `filename_extension` instead")]
    def extension
      filename_extension
    end

    @[Deprecated("Use `open_for_reading` instead")]
    def open
      open_for_reading
    end

    @[Deprecated("Use `download_to_temporary_file` instead")]
    def download
      download_to_temporary_file
    end

    @[Deprecated("Use `exists_in_storage?` instead")]
    def exists?
      exists_in_storage?
    end

    @[Deprecated("Use `delete_from_storage` instead")]
    def delete
      delete_from_storage
    end

    @[Deprecated("Use `storage_holding_this_file` instead")]
    def storage
      storage_holding_this_file
    end

    @[Deprecated("Use `Gemma::Uploader.new(storage_name)` instead")]
    def uploader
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
    def stream(destination : IO)
      copy_contents_to(destination)
    end

    @[Deprecated("Use `replace_contents_with` instead")]
    def replace(io : IO)
      replace_contents_with(io)
    end

    @[Deprecated("Use `storage_name:` instead")]
    def self.new(id : String, *, storage_key : String, metadata : FileMetadata = FileMetadata.new)
      new(id, storage_key, metadata)
    end

    @[Deprecated("Use `storage_location:` instead")]
    def self.new(*, id : String, storage_name : String, metadata : FileMetadata = FileMetadata.new)
      new(id, storage_name, metadata)
    end
  end

  struct FileMetadata
    @[Deprecated("Use `LIST_OF_KEYS_READ_FROM_THE_FILE` instead")]
    BUILT_IN_KEYS = LIST_OF_KEYS_READ_FROM_THE_FILE
    @[Deprecated("Use `original_filename` instead")]
    def filename
      original_filename
    end

    @[Deprecated("Use `size_in_bytes` instead")]
    def size
      size_in_bytes
    end

    @[Deprecated("Use `width_in_pixels` instead")]
    def width
      width_in_pixels
    end

    @[Deprecated("Use `height_in_pixels` instead")]
    def height
      height_in_pixels
    end

    @[Deprecated("Use `dimensions_in_pixels` instead")]
    def dimensions
      dimensions_in_pixels
    end

    @[Deprecated("Use `custom_metadata` instead")]
    def extra
      custom_metadata
    end

    @[Deprecated("Use `original_filename:` instead")]
    def self.new(*, filename : String?, size : Int64? = nil, width : Int32? = nil, height : Int32? = nil, extra : Hash(String, String) = Hash(String, String).new, mime_type : String? = nil)
      new(original_filename: filename, size_in_bytes: size, width_in_pixels: width, height_in_pixels: height, custom_metadata: extra, mime_type: mime_type)
    end

    @[Deprecated("Use `size_in_bytes:` instead")]
    def self.new(*, size : Int64?, width : Int32? = nil, height : Int32? = nil, extra : Hash(String, String) = Hash(String, String).new, mime_type : String? = nil)
      new(size_in_bytes: size, width_in_pixels: width, height_in_pixels: height, custom_metadata: extra, mime_type: mime_type)
    end

    @[Deprecated("Use `width_in_pixels:` instead")]
    def self.new(*, width : Int32?, height : Int32? = nil, extra : Hash(String, String) = Hash(String, String).new, mime_type : String? = nil)
      new(width_in_pixels: width, height_in_pixels: height, custom_metadata: extra, mime_type: mime_type)
    end

    @[Deprecated("Use `height_in_pixels:` instead")]
    def self.new(*, height : Int32?, extra : Hash(String, String) = Hash(String, String).new, mime_type : String? = nil)
      new(height_in_pixels: height, custom_metadata: extra, mime_type: mime_type)
    end

    @[Deprecated("Use `custom_metadata:` instead")]
    def self.new(*, extra : Hash(String, String), mime_type : String? = nil)
      new(custom_metadata: extra, mime_type: mime_type)
    end

    @[Deprecated("Use `original_filename=` instead")]
    def filename=(value : String?)
      self.original_filename = value
    end

    @[Deprecated("Use `size_in_bytes=` instead")]
    def size=(value : Int64?)
      self.size_in_bytes = value.try(&.to_u64)
    end

    @[Deprecated("Use `width_in_pixels=` instead")]
    def width=(value : Int32?)
      self.width_in_pixels = value.try(&.to_u32)
    end

    @[Deprecated("Use `height_in_pixels=` instead")]
    def height=(value : Int32?)
      self.height_in_pixels = value.try(&.to_u32)
    end

    @[Deprecated("Use `custom_metadata=` instead")]
    def extra=(value : Hash(String, String))
      self.custom_metadata = value
    end
  end
end
