# Compatibility through the 0.x series. Remove in 1.0.0.
module Gemma
  @[Deprecated("Use `FileAttachment` instead")]
  alias Attacher = FileAttachment
  @[Deprecated("Use `TemporaryFileReference` instead")]
  alias CachedFileReference = TemporaryFileReference

  class FileAttachment
    @[Deprecated("Use `Gemma::FileAttachment` instead")]
    module ClassMethods
      macro extended
        {% raise "Use a subclass of Gemma::FileAttachment instead. It owns load_from_database_column." %}
      end
    end

    @[Deprecated("Use `Gemma::FileAttachment` instead")]
    module InstanceMethods
      macro included
              {% raise "Use a subclass of Gemma::FileAttachment instead. It owns the attachment state." %}
            end
    end

    @[Deprecated("Use `attached_file` instead")]
    def file : StoredFile?
      attached_file
    end

    @[Deprecated("Use `attached_file` instead")]
    def get : StoredFile?
      attached_file
    end

    @[Deprecated("Use `attached_file` instead")]
    def data : StoredFile?
      attached_file
    end

    @[Deprecated("Use `attached_file!` instead")]
    def file! : StoredFile
      attached_file!
    end

    @[Deprecated("Use `has_an_attached_file?` instead")]
    def attached? : Bool
      has_an_attached_file?
    end

    @[Deprecated("Use `has_attached_file_changed?` instead")]
    def changed? : Bool
      has_attached_file_changed?
    end

    @[Deprecated("Use `store_permanently_and_delete_replaced_file` instead")]
    def promote_and_cleanup : Nil
      store_permanently_and_delete_replaced_file
    end

    @[Deprecated("Use `store_permanently_and_delete_replaced_file` instead")]
    def destroy_previous : Nil
      store_permanently_and_delete_replaced_file
    end

    @[Deprecated("Use `delete_attached_file_from_storage` instead")]
    def destroy : Nil
      delete_attached_file_from_storage
    end

    @[Deprecated("Use `json_for_database_column` instead")]
    def column_data : String?
      json_for_database_column
    end

    @[Deprecated("Use `uploader_for_attached_files` instead")]
    def self.uploader_class : Gemma::Uploader.class
      uploader_for_attached_files
    end

    @[Deprecated("Use `self.class.uploader_for_attached_files` instead")]
    def uploader_class : Gemma::Uploader.class
      self.class.uploader_for_attached_files
    end

    @[Deprecated("Use `attached_file:` instead")]
    def self.new(*, file : StoredFile?, cache_key : String = "temporary", store_key : String = "permanent") : self
      new(attached_file: file, temporary_storage_name: cache_key, permanent_storage_name: store_key)
    end

    @[Deprecated("Use `temporary_storage_name:` instead")]
    def self.new(*, cache_key : String, store_key : String = "permanent") : self
      new(temporary_storage_name: cache_key, permanent_storage_name: store_key)
    end

    @[Deprecated("Use `permanent_storage_name:` instead")]
    def self.new(*, store_key : String) : self
      new(permanent_storage_name: store_key)
    end

    @[Deprecated("Use `temporary_storage_name:` instead")]
    def self.new(file : StoredFile?, *, cache_key : String, store_key : String = "permanent") : self
      new(file, temporary_storage_name: cache_key, permanent_storage_name: store_key)
    end

    @[Deprecated("Use `permanent_storage_name:` instead")]
    def self.new(file : StoredFile?, *, store_key : String) : self
      new(file, permanent_storage_name: store_key)
    end

    @[Deprecated("Use `load_from_database_column` instead")]
    def self.from_column(json : String? = nil, *, cache_key : String = "temporary", store_key : String = "permanent", **options) : self
      load_from_database_column(options.fetch(:data, json), temporary_storage_name: cache_key, permanent_storage_name: store_key)
    end

    @[Deprecated("Use `FileAttachment.load_from_database_column` instead")]
    def load_column(json : String? = nil, **options) : StoredFile?
      restore_attached_file(self.class.load_from_database_column(options.fetch(:data, json)).attached_file)
    end

    @[Deprecated("Use `FileAttachment.new` instead")]
    def self.from_data(stored_file : StoredFile? = nil, *, cache_key : String = "temporary", store_key : String = "permanent", **options) : self
      new(options.fetch(:data, stored_file), cache_key, store_key)
    end

    @[Deprecated("Use `FileAttachment.new` instead")]
    def load_data(stored_file : StoredFile? = nil, **options) : StoredFile?
      restore_attached_file(options.fetch(:data, stored_file))
    end

    @[Deprecated("Use `FileAttachment.new` instead")]
    def set(file : StoredFile?) : StoredFile?
      restore_attached_file(file)
    end

    @[Deprecated("Use `replace_attached_file_with` instead")]
    def file=(file : StoredFile?) : StoredFile?
      replace_attached_file_with(file)
    end

    @[Deprecated("Use `replace_attached_file_with` instead")]
    def change(file : StoredFile?) : StoredFile?
      replace_attached_file_with(file)
    end

    @[Deprecated("Use `attach_new_upload` instead")]
    def assign(value : IO?, **options) : StoredFile?
      attach_cached_before_version_0_8(value, **options)
    end

    @[Deprecated("Use `attach_new_upload or attach_temporary_file_from_reference` instead")]
    def attach_cached(value : Input, **options) : StoredFile? forall Input
      attach_cached_before_version_0_8(value, **options)
    end

    @[Deprecated("Use `attach_temporary_file_from_reference(reference:)` instead")]
    def attach_cached(*, reference : TemporaryFileReference) : StoredFile?
      attach_temporary_file_from_reference(reference)
    end

    @[Deprecated("Use `attach_new_upload(file_contents:)` instead")]
    def attach_cached(*, part : Input, **options) : StoredFile? forall Input
      attach_cached_before_version_0_8(part, **options)
    end

    @[Deprecated("Use `attach_new_upload(file_contents:) then move_attached_file_to_permanent_storage` instead")]
    def attach(*, part : Input, storage : String = @permanent_storage_name, **options) : StoredFile? forall Input
      stored = self.class.uploader_for_attached_files.new(storage).upload_before_version_0_8(part, **options)
      replace_attached_file_with(stored)
    end

    private def attach_cached_before_version_0_8(value, **options)
      return attached_file if FileAttachment.empty_form_field?(value)
      if value.is_a?(TemporaryFileReference) || value.is_a?(String) || value.is_a?(Hash) || value.is_a?(StoredFile)
        attach_temporary_file_from_reference(value)
      else
        attach_previous_upload(value, **options)
      end
    end

    @[Deprecated("Use `attach_new_upload then move_attached_file_to_permanent_storage` instead")]
    def attach(io : Input, storage : String = @permanent_storage_name, **options) : StoredFile? forall Input
      stored = self.class.uploader_for_attached_files.new(storage).upload_before_version_0_8(io, **options) if io
      replace_attached_file_with(stored)
    end

    @[Deprecated("Use `upload_to_storage_named` instead")]
    def upload(io : Input, storage : String = @permanent_storage_name, **options) : StoredFile forall Input
      self.class.uploader_for_attached_files.new(storage).upload_before_version_0_8(io, **options)
    end

    private def attach_previous_upload(value, *, location : String? = nil, metadata : Hash(String, String)? = nil, max_size : Int64? = nil, **options) : StoredFile?
      return replace_attached_file_with(nil) if value.nil?
      limit = max_size || self.class.uploader_for_attached_files.new(@temporary_storage_name).size_limit_for_upload
      if value.is_a?(IO)
        attach_new_upload(value, storage_location: location, custom_metadata: metadata, maximum_file_size_in_bytes: limit, original_filename: options[:filename]?, content_type_declared_by_client: options[:declared_content_type]?)
      else
        attach_new_upload(value, storage_location: location, custom_metadata: metadata, maximum_file_size_in_bytes: limit)
      end
    end

    private def move_previous_upload(storage_name : String, *, location : String? = nil, max_size : Int64? = nil) : StoredFile?
      if max_size
        move_attached_file_to_permanent_storage(storage_name, storage_location: location, maximum_file_size_in_bytes: max_size)
      else
        move_attached_file_to_permanent_storage(storage_name, storage_location: location)
      end
    end

    @[Deprecated("Use `move_attached_file_to_permanent_storage` instead")]
    def promote_cached(**options) : StoredFile?
      move_previous_upload(@permanent_storage_name, **options) if has_attached_file_changed? && is_file_in_temporary_storage?
    end

    @[Deprecated("Use `move_attached_file_to_permanent_storage` instead")]
    def promote(storage : String = @permanent_storage_name, **options) : StoredFile?
      move_previous_upload(storage, **options)
    end

    @[Deprecated("Use `delete_attached_file_from_storage` instead")]
    def destroy_attached : Nil
      delete_attached_file_from_storage unless is_file_in_temporary_storage?
    end

    @[Deprecated("Use `url_of_attached_file` instead")]
    def url(**options) : String?
      url_of_attached_file(**options)
    end

    @[Deprecated("Use `is_file_in_temporary_storage?` instead")]
    def cached?(file : StoredFile? = attached_file) : Bool
      is_file_in_temporary_storage?(file)
    end

    @[Deprecated("Use `is_file_in_permanent_storage?` instead")]
    def stored?(file : StoredFile? = attached_file) : Bool
      is_file_in_permanent_storage?(file)
    end

    @[Deprecated("Use `temporary_storage_name:` instead")]
    def cache_key : String
      @temporary_storage_name
    end

    @[Deprecated("Use `permanent_storage_name:` instead")]
    def store_key : String
      @permanent_storage_name
    end

    @[Deprecated("Use `upload_context` instead")]
    def context : Hash(String, String)
      upload_context
    end
  end

  struct TemporaryFileReference
    @[Deprecated("Use `MetadataGivenByClient` instead")]
    alias ClientMetadata = MetadataGivenByClient

    struct MetadataGivenByClient
      @[Deprecated("Use `original_filename` instead")]
      def filename : String?
        original_filename
      end

      @[Deprecated("Use `original_filename:` instead")]
      def self.new(*, filename : String?) : self
        new(filename)
      end
    end

    @[Deprecated("Use `storage_location` instead")]
    def id : String
      storage_location
    end

    @[Deprecated("Use `storage_name` instead")]
    def storage_key : String
      storage_name
    end

    @[Deprecated("Use `storage_name:` instead")]
    def self.new(id : String, *, storage_key : String, metadata : MetadataGivenByClient = MetadataGivenByClient.new) : self
      new(id, storage_key, metadata)
    end

    @[Deprecated("Use `storage_location:` instead")]
    def self.new(*, id : String, storage_name : String, metadata : MetadataGivenByClient = MetadataGivenByClient.new) : self
      new(id, storage_name, metadata)
    end

    @[Deprecated("Use `parse_untrusted_json` instead")]
    def self.parse(json : String) : self
      parse_untrusted_json(json)
    end

    @[Deprecated("Use `is_valid_storage_location?` instead")]
    def self.valid_id?(id : String) : Bool
      is_valid_storage_location?(id)
    end
  end
end
