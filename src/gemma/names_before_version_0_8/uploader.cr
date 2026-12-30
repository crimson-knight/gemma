# Compatibility through the 0.x series. Remove in 1.0.0.
module Gemma
  class Uploader
    @[Deprecated("Use `FileAttachment` instead")]
    alias Attacher = FileAttachment
    @[Deprecated("Use `storage_name:` instead")]
    def self.new(*, storage_key : String) : self
      new(storage_key)
    end

    @[Deprecated("Use `upload_to_storage_named(storage_name, file_contents)` instead")]
    def self.upload(io : Input, storage : String, **options) : StoredFile forall Input
      new(storage).upload_before_version_0_8(io, **options)
    end

    @[Deprecated("Use `upload_file(file_contents, storage_location:, original_filename:, content_type_declared_by_client:, custom_metadata:, maximum_file_size_in_bytes:)` instead")]
    def upload(io : Input, **options) : StoredFile forall Input
      upload_before_version_0_8(io, **options)
    end

    @[Deprecated("Use `upload_file(file_contents:, storage_location:, maximum_file_size_in_bytes:)` instead")]
    def upload(*, source : Gemma::StoredFile, **options) : StoredFile
      upload_before_version_0_8(source, **options)
    end

    @[Deprecated("Use `upload_file(file_contents:, storage_location:, custom_metadata:, maximum_file_size_in_bytes:)` instead")]
    def upload(*, part : Input, **options) : StoredFile forall Input
      upload_before_version_0_8(part, **options)
    end

    # :nodoc:
    def upload_before_version_0_8(io : IO, *, location : String? = nil, filename : String? = nil, declared_content_type : String? = nil, metadata : Hash(String, String)? = nil, max_size : (Int64 | UInt64)? = size_limit_for_upload) : StoredFile
      upload_file(io, storage_location: location, original_filename: filename, content_type_declared_by_client: declared_content_type, custom_metadata: metadata, maximum_file_size_in_bytes: max_size)
    end

    # :nodoc:
    def upload_before_version_0_8(io : StoredFile, *, location : String? = nil, max_size : (Int64 | UInt64)? = size_limit_for_upload) : StoredFile
      upload_file(io, storage_location: location, maximum_file_size_in_bytes: max_size)
    end

    # :nodoc:
    def upload_before_version_0_8(io : Input, *, location : String? = nil, metadata : Hash(String, String)? = nil, max_size : (Int64 | UInt64)? = size_limit_for_upload) : StoredFile forall Input
      upload_file(io, storage_location: location, custom_metadata: metadata, maximum_file_size_in_bytes: max_size)
    end

    @[Deprecated("Use `storage_written_to` instead")]
    def storage : Storage::Base
      storage_written_to
    end

    @[Deprecated("Use `storage_name` instead")]
    def storage_key : String
      storage_name
    end

    @[Deprecated("Use `maximum_file_size_in_bytes` instead")]
    def max_size : UInt64?
      maximum_file_size_in_bytes
    end

    @[Deprecated("Use `generate_random_file_name` instead")]
    def generate_uid : String
      generate_random_file_name
    end

    @[Deprecated("Use `generate_storage_location_for` instead")]
    def generate_location(metadata : FileMetadata) : String
      generate_storage_location_for(metadata)
    end

    @[Deprecated("Use `read_custom_metadata_from` instead")]
    def custom_metadata(io : IO, metadata : FileMetadata) : Hash(String, String)
      read_custom_metadata_from(io, metadata)
    end

    @[Deprecated("Use `read_metadata_from` instead")]
    def extract_metadata(prefix : Bytes, metadata : FileMetadata) : FileMetadata
      read_metadata_from(prefix, metadata)
    end

    @[Deprecated("Use `detect_mime_type_from` instead")]
    def detect_mime_type(prefix : Bytes, metadata : FileMetadata) : String?
      detect_mime_type_from(prefix, metadata)
    end

    @[Deprecated("Use `read_metadata_of_file_stored_at` instead")]
    def extract_stored_metadata(id : String, filename : String? = nil) : FileMetadata
      read_metadata_of_file_stored_at(id, filename)
    end

    @[Deprecated("Use `include Gemma::UploaderFeatures::RecordImageDimensions` instead")]
    macro load_plugin(plugin, **options)
     {% if plugin.stringify.ends_with?("AddMetadata") %}
       {% raise "Override def read_custom_metadata_from(first_bytes_of_file : IO, metadata : Gemma::FileMetadata) instead" %}
     {% elsif plugin.stringify.ends_with?("Column") %}
       {% raise "Use FileAttachment.load_from_database_column and json_for_database_column instead" %}
     {% elsif plugin.stringify.ends_with?("DetermineMimeType") %}
       {% raise "Use include Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool instead" %}
     {% else %}
       {% raise "Use include Gemma::UploaderFeatures::RecordImageDimensions instead" %}
     {% end %}
    end

    @[Deprecated("Use `include Gemma::UploaderFeatures::RecordImageDimensions` instead")]
    macro finalize_plugins!
     {% raise "Delete the call. Use include Gemma::UploaderFeatures::RecordImageDimensions instead" %}
    end

    # :nodoc:
    def upload_file(file_contents : T, *, maximum_file_size_in_bytes : Int64, **options) : StoredFile forall T
      upload_file(file_contents, **options.merge({maximum_file_size_in_bytes: Gemma.validate_nonnegative_size(maximum_file_size_in_bytes)}))
    end

    # Calls the app's hook only for a subclass that implemented the old spelling.
    # Keeping dispatch separate lets its super call reach the current implementation.
    macro support_previous_uploader_hooks
      @[Deprecated("Use `FileAttachment` instead")]
      alias Attacher = FileAttachment

      private def location_for_upload(metadata : Gemma::FileMetadata) : String
        \{% if (owner = ([@type] + @type.ancestors).find { |ancestor| ancestor < Gemma::Uploader && ancestor.methods.any? { |operation| operation.name == "generate_location" || operation.name == "generate_storage_location_for" } }) && !owner.methods.any? { |operation| operation.name == "generate_storage_location_for" } %}
          generate_location(metadata)
        \{% else %}
          generate_storage_location_for(metadata)
        \{% end %}
      end

      private def metadata_for_upload(first_bytes_of_file : Bytes, metadata : Gemma::FileMetadata) : Gemma::FileMetadata
        \{% if (owner = ([@type] + @type.ancestors).find { |ancestor| ancestor < Gemma::Uploader && ancestor.methods.any? { |operation| operation.name == "extract_metadata" || operation.name == "read_metadata_from" } }) && !owner.methods.any? { |operation| operation.name == "read_metadata_from" } %}
          extract_metadata(first_bytes_of_file, metadata)
        \{% else %}
          read_metadata_from(first_bytes_of_file, metadata)
        \{% end %}
      end

      private def custom_fields_for_upload(first_bytes_of_file : IO, metadata : Gemma::FileMetadata) : Hash(String, String)
        \{% if (owner = ([@type] + @type.ancestors).find { |ancestor| ancestor < Gemma::Uploader && ancestor.methods.any? { |operation| operation.name == "custom_metadata" || operation.name == "read_custom_metadata_from" } }) && !owner.methods.any? { |operation| operation.name == "read_custom_metadata_from" } %}
          custom_metadata(first_bytes_of_file, metadata)
        \{% else %}
          read_custom_metadata_from(first_bytes_of_file, metadata)
        \{% end %}
      end

      # :nodoc:
      def size_limit_for_upload : UInt64?
        \{% if (owner = ([@type] + @type.ancestors).find { |ancestor| ancestor < Gemma::Uploader && ancestor.methods.any? { |operation| operation.name == "max_size" || operation.name == "maximum_file_size_in_bytes" } }) && !owner.methods.any? { |operation| operation.name == "maximum_file_size_in_bytes" } %}
          limit = max_size()
          limit.is_a?(Int64) ? Gemma.validate_nonnegative_size(limit) : limit
        \{% else %}
          maximum_file_size_in_bytes()
        \{% end %}
      end

      private def random_name_for_upload : String
        \{% if (owner = ([@type] + @type.ancestors).find { |ancestor| ancestor < Gemma::Uploader && ancestor.methods.any? { |operation| operation.name == "generate_uid" || operation.name == "generate_random_file_name" } }) && !owner.methods.any? { |operation| operation.name == "generate_random_file_name" } %}
          generate_uid()
        \{% else %}
          generate_random_file_name()
        \{% end %}
      end

      private def mime_type_for_upload(first_bytes_of_file : Bytes, metadata : Gemma::FileMetadata) : String?
        \{% if (owner = ([@type] + @type.ancestors).find { |ancestor| ancestor < Gemma::Uploader && ancestor.methods.any? { |operation| operation.name == "detect_mime_type" || operation.name == "detect_mime_type_from" } }) && !owner.methods.any? { |operation| operation.name == "detect_mime_type_from" } %}
          detect_mime_type(first_bytes_of_file, metadata)
        \{% else %}
          detect_mime_type_from(first_bytes_of_file, metadata)
        \{% end %}
      end
    end

    private def location_for_upload(metadata : Gemma::FileMetadata) : String
      generate_storage_location_for(metadata)
    end

    private def metadata_for_upload(first_bytes_of_file : Bytes, metadata : Gemma::FileMetadata) : Gemma::FileMetadata
      read_metadata_from(first_bytes_of_file, metadata)
    end

    private def custom_fields_for_upload(first_bytes_of_file : IO, metadata : Gemma::FileMetadata) : Hash(String, String)
      read_custom_metadata_from(first_bytes_of_file, metadata)
    end

    # :nodoc:
    def size_limit_for_upload : UInt64?
      maximum_file_size_in_bytes()
    end

    private def random_name_for_upload : String
      generate_random_file_name()
    end

    private def mime_type_for_upload(first_bytes_of_file : Bytes, metadata : Gemma::FileMetadata) : String?
      detect_mime_type_from(first_bytes_of_file, metadata)
    end
  end
end
