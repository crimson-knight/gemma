# Compatibility through the 0.x series. Remove in 1.0.0.
module Gemma
  # :nodoc:
  def self.validate_nonnegative_size(limit : Int64) : UInt64
    raise ArgumentError.new("maximum_file_size_in_bytes must be nonnegative") if limit < 0
    limit.to_u64
  end

  class SizeLimitedIO
    # :nodoc:
    def self.new(source : IO, limit : Int64) : self
      new(source, Gemma.validate_nonnegative_size(limit))
    end
  end

  @[Deprecated("Use `upload_to_storage_named(storage_name, file_contents)` instead")]
  def self.upload(io : Input, storage : String, **options) : StoredFile forall Input
    Uploader.new(storage).upload_before_version_0_8(io, **options)
  end

  @[Deprecated("Use `upload_to_temporary_storage` instead")]
  def self.cache(io : Input, **options) : StoredFile forall Input
    Uploader.new("temporary").upload_before_version_0_8(io, **options)
  end

  @[Deprecated("Use `upload_to_permanent_storage` instead")]
  def self.store(io : Input, **options) : StoredFile forall Input
    Uploader.new("permanent").upload_before_version_0_8(io, **options)
  end

  @[Deprecated("Use `load_stored_file_from_trusted_json` instead")]
  def self.uploaded_file(json : String) : StoredFile
    load_stored_file_from_trusted_json(json)
  end

  @[Deprecated("Use `with_temporary_copy_of` instead")]
  def self.with_file(io : IO | StoredFile, & : File -> T) : T forall T
    with_temporary_copy_of(io) { |file| yield file }
  end

  @[Deprecated("Use `with_temporary_copy_of(file_contents:)` instead")]
  def self.with_file(*, uploaded_file : StoredFile, & : File -> T) : T forall T
    with_temporary_copy_of(uploaded_file) { |copy| yield copy }
  end

  @[Deprecated("Use `log_warning` instead")]
  def self.warn(message : String) : Nil
    log_warning(message)
  end

  @[Deprecated("Use `original_filename_given_by_client` instead")]
  def self.client_filename(io : IO) : String?
    original_filename_given_by_client(io)
  end

  @[Deprecated("Use `content_type_declared_by_client` instead")]
  def self.declared_content_type(io : IO) : String?
    content_type_declared_by_client(io)
  end

  @[Deprecated("Use `media_type_without_parameters` instead")]
  def self.media_type(content_type : String) : String?
    media_type_without_parameters(content_type)
  end

  @[Deprecated("Use `read_first_bytes_of` instead")]
  def self.read_prefix(io : IO, limit : Int32) : Bytes
    raise ArgumentError.new("limit must be nonnegative") if limit < 0
    read_first_bytes_of(io, limit.to_u32)
  end
end
