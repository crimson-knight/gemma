# Compatibility through the 0.x series. Remove in 1.0.0.
module Gemma
  module Storage
    abstract class Base
      alias FileMetadata = Gemma::FileMetadata
      @[Deprecated("Use `write_file` instead")]
      def upload(io : IO, id : String, metadata : FileMetadata = FileMetadata.new) : Nil
        write_file(io, id, metadata)
      end

      @[Deprecated("Use `open_file_for_reading` instead")]
      def open(id : String) : IO
        open_file_for_reading(id)
      end

      @[Deprecated("Use `url_of_file_at` instead")]
      def url(id : String, **options) : String
        url_of_file_at(id, **options)
      end

      @[Deprecated("Use `does_file_exist_at?` instead")]
      def exists?(id : String) : Bool
        does_file_exist_at?(id)
      end

      @[Deprecated("Use `delete_file_at` instead")]
      def delete(id : String) : Nil
        delete_file_at(id)
      end

      macro inherited
        {% if @type.superclass.name.stringify == "Gemma::Storage::Base" %}
          def write_file(file_contents : IO, storage_location : String, metadata : FileMetadata = FileMetadata.new) : Nil
            \{% if @type.methods.any? { |operation| operation.name == "upload" } %}
              upload(file_contents, storage_location, metadata)
            \{% else %}
              \{% raise "Implement write_file on your Gemma storage." %}
            \{% end %}
          end

          def open_file_for_reading(storage_location : String) : IO
            \{% if @type.methods.any? { |operation| operation.name == "open" } %}
              open(storage_location)
            \{% else %}
              \{% raise "Implement open_file_for_reading on your Gemma storage." %}
            \{% end %}
          end

          def url_of_file_at(storage_location : String, **options) : String
            \{% if @type.methods.any? { |operation| operation.name == "url" } %}
              url(storage_location, **options)
            \{% else %}
              \{% raise "Implement url_of_file_at on your Gemma storage." %}
            \{% end %}
          end

          def does_file_exist_at?(storage_location : String) : Bool
            \{% if @type.methods.any? { |operation| operation.name == "exists?" } %}
              exists?(storage_location)
            \{% else %}
              \{% raise "Implement does_file_exist_at? on your Gemma storage." %}
            \{% end %}
          end

          def delete_file_at(storage_location : String) : Nil
            \{% if @type.methods.any? { |operation| operation.name == "delete" } %}
              delete(storage_location)
            \{% else %}
              \{% raise "Implement delete_file_at on your Gemma storage." %}
            \{% end %}
          end
        {% else %}
          # A previous adapter may specialize a built-in adapter and call
          # super. Dispatch separately to keep that super call acyclic.
          def delete_attached_location(storage_location : String) : Nil
            \{% if @type.methods.any? { |operation| operation.name == "delete" } && !@type.methods.any? { |operation| operation.name == "delete_file_at" } %}
              delete(storage_location)
            \{% else %}
              delete_file_at(storage_location)
            \{% end %}
          end
        {% end %}
      end

      # :nodoc:
      def delete_attached_location(storage_location : String) : Nil
        delete_file_at(storage_location)
      end
    end

    class Memory
      @[Deprecated("Use `contents_by_storage_location` instead")]
      def store
        contents_by_storage_location
      end

      @[Deprecated("Use `delete_all_files` instead")]
      def clear!
        delete_all_files
      end

      @[Deprecated("Use `delete_files_with_location_starting_with` instead")]
      def delete_prefixed(delete_prefix : String)
        delete_files_with_location_starting_with(delete_prefix)
      end
    end

    class FileSystem
      @[Deprecated("Use `DEFAULT_FILE_PERMISSIONS` instead")]
      DEFAULT_PERMISSIONS = DEFAULT_FILE_PERMISSIONS
      @[Deprecated("Use `subdirectory` instead")]
      def prefix
        subdirectory
      end

      @[Deprecated("Use `delete_empty_directories?` instead")]
      def clean?
        delete_empty_directories?
      end

      @[Deprecated("Use `file_permissions` instead")]
      def permissions
        file_permissions
      end

      @[Deprecated("Use `absolute_storage_directory` instead")]
      def expanded_directory
        absolute_storage_directory
      end

      @[Deprecated("Use `absolute_path_of_file_at` instead")]
      def path(id : String)
        absolute_path_of_file_at(id)
      end

      @[Deprecated("Use `subdirectory:` instead")]
      def self.new(directory : String, *, prefix : String?, clean : Bool = true, permissions : Int32 = DEFAULT_FILE_PERMISSIONS, directory_permissions : Int32 = DEFAULT_DIRECTORY_PERMISSIONS)
        new(directory, subdirectory: prefix, delete_empty_directories: clean, file_permissions: permissions, directory_permissions: directory_permissions)
      end

      @[Deprecated("Use `delete_empty_directories:` instead")]
      def self.new(directory : String, *, clean : Bool, permissions : Int32 = DEFAULT_FILE_PERMISSIONS, directory_permissions : Int32 = DEFAULT_DIRECTORY_PERMISSIONS)
        new(directory, delete_empty_directories: clean, file_permissions: permissions, directory_permissions: directory_permissions)
      end

      @[Deprecated("Use `file_permissions:` instead")]
      def self.new(directory : String, *, permissions : Int32, directory_permissions : Int32 = DEFAULT_DIRECTORY_PERMISSIONS)
        new(directory, file_permissions: permissions, directory_permissions: directory_permissions)
      end
    end

    class S3
      @[Deprecated("Use `UnexpectedResponseError` instead")]
      alias ResponseError = UnexpectedResponseError
      @[Deprecated("Use `SignatureVersion4` instead")]
      alias SignatureV4 = SignatureVersion4

      class UnexpectedResponseError
        @[Deprecated("Use `requested_resource` instead")]
        def resource
          requested_resource
        end

        @[Deprecated("Use `requested_resource:` instead")]
        def self.new(http_method : String, *, resource : String, status_code : Int32, response_body : String)
          new(http_method, resource, status_code, response_body)
        end
      end

      class Client
        @[Deprecated("Use `region_name` instead")]
        def region
          region_name
        end

        @[Deprecated("Use `access_key_id` instead")]
        def aws_access_key
          access_key_id
        end

        @[Deprecated("Use `endpoint_url` instead")]
        def endpoint
          endpoint_url
        end

        @[Deprecated("Use `build_signed_request` instead")]
        def sign_request(http_method : String, bucket : String, key : String, headers : HTTP::Headers, body : Bytes?, signed_at : Time = Time.utc)
          build_signed_request(http_method, bucket, key, headers, body, signed_at)
        end

        @[Deprecated("Use `region_name:, access_key_id:, secret_access_key:, endpoint_url:` instead")]
        def self.new(region : String, aws_access_key : String, aws_secret_key : String, *, endpoint : String?, addressing_style : AddressingStyle? = nil)
          new(region, aws_access_key, aws_secret_key, endpoint_url: endpoint, addressing_style: addressing_style)
        end

        @[Deprecated("Use `region_name:, access_key_id:, secret_access_key:, endpoint_url:` instead")]
        def self.new(*, region : String, aws_access_key : String, aws_secret_key : String, endpoint : String? = nil, addressing_style : AddressingStyle? = nil)
          new(region, aws_access_key, aws_secret_key, endpoint_url: endpoint, addressing_style: addressing_style)
        end

        @[Deprecated("Use `region_name:, access_key_id:, secret_access_key:, endpoint_url:` instead")]
        def self.new(region : String, *, aws_access_key : String, aws_secret_key : String, endpoint : String? = nil, addressing_style : AddressingStyle? = nil)
          new(region, aws_access_key, aws_secret_key, endpoint_url: endpoint, addressing_style: addressing_style)
        end

        @[Deprecated("Use `region_name:, access_key_id:, secret_access_key:, endpoint_url:` instead")]
        def self.new(region : String, aws_access_key : String, *, aws_secret_key : String, endpoint : String? = nil, addressing_style : AddressingStyle? = nil)
          new(region, aws_access_key, aws_secret_key, endpoint_url: endpoint, addressing_style: addressing_style)
        end
      end

      @[Deprecated("Use `bucket_name` instead")]
      def bucket
        bucket_name
      end

      @[Deprecated("Use `are_files_public?` instead")]
      def public?
        are_files_public?
      end

      @[Deprecated("Use `object_key_for` instead")]
      def object_key(id : String)
        object_key_for(id)
      end

      @[Deprecated("Use `key_prefix:` instead")]
      def self.new(bucket : String, client : Client, *, prefix : String?, upload_options : Hash(String, String) = Hash(String, String).new, public : Bool = false)
        new(bucket, client, key_prefix: prefix, headers_sent_with_each_upload: upload_options, are_files_public: public)
      end

      @[Deprecated("Use `headers_sent_with_each_upload:` instead")]
      def self.new(bucket : String, client : Client, *, upload_options : Hash(String, String), public : Bool = false)
        new(bucket, client, headers_sent_with_each_upload: upload_options, are_files_public: public)
      end

      @[Deprecated("Use `are_files_public:` instead")]
      def self.new(bucket : String, client : Client, *, public : Bool)
        new(bucket, client, are_files_public: public)
      end

      @[Deprecated("Use `bucket_name:, key_prefix:, headers_sent_with_each_upload:, are_files_public:` instead")]
      def self.new(*, bucket : String, client : Client, prefix : String? = nil, upload_options : Hash(String, String) = Hash(String, String).new, public : Bool = false)
        new(bucket, client, prefix, upload_options, public)
      end

      enum AddressingStyle
        @[Deprecated("Use `bucket_in_host_name?` instead")]
        def virtual_hosted?
          bucket_in_host_name?
        end

        @[Deprecated("Use `bucket_in_path?` instead")]
        def path?
          bucket_in_path?
        end
      end
    end
  end
end
