require "./base"

module Gemma
  module Storage
    # Keeps files in a hash in memory, for specs and development. Access is
    # synchronized, so fibers on several threads can share one instance.
    class Memory < Storage::Base
      @mutex = Mutex.new

      def initialize
        @contents_by_storage_location = {} of String => Bytes
      end

      # Returns a copy of the stored files keyed by storage_location; each content is
      # copied too, so changing it never changes the storage.
      # :nodoc:
      def contents_by_storage_location : Hash(String, Bytes)
        @mutex.synchronize { @contents_by_storage_location.transform_values(&.dup) }
      end

      def write_file(file_contents : IO, storage_location : String, metadata : FileMetadata = FileMetadata.new) : Nil
        content = file_contents.getb_to_end
        @mutex.synchronize { @contents_by_storage_location[storage_location] = content }
      end

      def open_file_for_reading(storage_location : String) : IO
        content = @mutex.synchronize { @contents_by_storage_location[storage_location]? }
        raise Gemma::FileNotFoundInStorageError.new("file #{storage_location.inspect} not found on storage") unless content

        IO::Memory.new(content, writable: false)
      end

      def does_file_exist_at?(storage_location : String) : Bool
        @mutex.synchronize { @contents_by_storage_location.has_key?(storage_location) }
      end

      def url_of_file_at(storage_location : String, **options) : String
        "memory://#{storage_location}"
      end

      def delete_file_at(storage_location : String) : Nil
        @mutex.synchronize { @contents_by_storage_location.delete(storage_location) }
        nil
      end

      # Deletes every file whose storage_location starts with *beginning_of_location* followed by
      # `/`.
      def delete_files_with_location_starting_with(beginning_of_location : String) : Nil
        directory_prefix = beginning_of_location.chomp("/") + "/"
        @mutex.synchronize { @contents_by_storage_location.reject! { |key, _value| key.starts_with?(directory_prefix) } }
        nil
      end

      def delete_all_files : Nil
        @mutex.synchronize { @contents_by_storage_location.clear }
      end
    end
  end
end
