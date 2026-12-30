# Compatibility through the 0.x series. Remove in 1.0.0.
module Gemma
  @[Deprecated("Use `upload_to_storage_named(storage_name, file_contents)` instead")]
  def self.upload(io, storage : String, **options) : StoredFile
    Uploader.new(storage).upload_before_version_0_8(io, **options)
  end

  @[Deprecated("Use `upload_to_temporary_storage` instead")]
  def self.cache(io, **options) : StoredFile
    Uploader.new("temporary").upload_before_version_0_8(io, **options)
  end

  @[Deprecated("Use `upload_to_permanent_storage` instead")]
  def self.store(io, **options) : StoredFile
    Uploader.new("permanent").upload_before_version_0_8(io, **options)
  end

  @[Deprecated("Use `load_stored_file_from_trusted_json` instead")]
  def self.uploaded_file(json : String)
    load_stored_file_from_trusted_json(json)
  end

  @[Deprecated("Use `with_temporary_copy_of` instead")]
  def self.with_file(io, &)
    with_temporary_copy_of(io) { |file| yield file }
  end

  @[Deprecated("Use `with_temporary_copy_of(file_contents:)` instead")]
  def self.with_file(*, uploaded_file : StoredFile, &)
    with_temporary_copy_of(uploaded_file) { |copy| yield copy }
  end

  @[Deprecated("Use `log_warning` instead")]
  def self.warn(message : String)
    log_warning(message)
  end

  @[Deprecated("Use `original_filename_given_by_client` instead")]
  def self.client_filename(io : IO)
    original_filename_given_by_client(io)
  end

  @[Deprecated("Use `content_type_declared_by_client` instead")]
  def self.declared_content_type(io : IO)
    content_type_declared_by_client(io)
  end

  @[Deprecated("Use `media_type_without_parameters` instead")]
  def self.media_type(content_type : String)
    media_type_without_parameters(content_type)
  end

  @[Deprecated("Use `read_first_bytes_of` instead")]
  def self.read_prefix(io : IO, limit : Int32)
    read_first_bytes_of(io, limit)
  end
end
