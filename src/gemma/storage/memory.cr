require "./base"

module Gemma
  module Storage
    # Keeps files in a hash in memory, for specs and development. Access is
    # synchronized, so fibers on several threads can share one instance.
    class Memory < Storage::Base
      @mutex = Mutex.new
      @last_write_by_location = {} of String => Time

      # Creates an empty in-memory storage.
      def initialize
        @contents_by_storage_location = {} of String => Bytes
      end

      # Returns a copy of the stored files keyed by storage_location; each content is
      # copied too, so changing it never changes the storage.
      # :nodoc:
      def contents_by_storage_location : Hash(String, Bytes)
        @mutex.synchronize { @contents_by_storage_location.transform_values(&.dup) }
      end

      # Stores the remaining bytes at *storage_location* and records the write time.
      def write_file(file_contents : IO, storage_location : String, metadata : FileMetadata = FileMetadata.new) : Nil
        validate_storage_location(storage_location)
        content = file_contents.getb_to_end
        @mutex.synchronize do
          @contents_by_storage_location[storage_location] = content
          @last_write_by_location[storage_location] = Time.utc
        end
      end

      # Opens a read-only stream or raises FileNotFoundInStorageError.
      def open_file_for_reading(storage_location : String) : IO
        validate_storage_location(storage_location)
        content = @mutex.synchronize { @contents_by_storage_location[storage_location]? }
        raise Gemma::FileNotFoundInStorageError.new("file #{storage_location.inspect} not found on storage") unless content

        IO::Memory.new(content, writable: false)
      end

      # Checks whether this storage holds the location.
      def does_file_exist_at?(storage_location : String) : Bool
        validate_storage_location(storage_location)
        @mutex.synchronize { @contents_by_storage_location.has_key?(storage_location) }
      end

      # Returns a memory:// address for the location.
      def url_of_file_at(storage_location : String, **options) : String
        validate_storage_location(storage_location)
        "memory://#{storage_location}"
      end

      # Removes the file and its write time if present.
      def delete_file_at(storage_location : String) : Nil
        validate_storage_location(storage_location)
        @mutex.synchronize do
          @contents_by_storage_location.delete(storage_location)
          @last_write_by_location.delete(storage_location)
        end
        nil
      end

      # Deletes files last written before *cutoff* and returns the count.
      def delete_files_modified_before(cutoff : Time) : UInt64
        @mutex.synchronize do
          previous_count = @last_write_by_location.size
          @last_write_by_location.reject! do |location, written_at|
            expired = written_at < cutoff
            @contents_by_storage_location.delete(location) if expired
            expired
          end
          (previous_count - @last_write_by_location.size).to_u64
        end
      end

      # Deletes every file whose storage_location starts with *beginning_of_location* followed by
      # `/`.
      def delete_files_with_location_starting_with(beginning_of_location : String) : Nil
        directory_prefix = beginning_of_location.chomp("/") + "/"
        @mutex.synchronize do
          @contents_by_storage_location.reject! { |key, _value| key.starts_with?(directory_prefix) }
          @last_write_by_location.reject! { |key, _value| key.starts_with?(directory_prefix) }
        end
        nil
      end

      # Clears all files and their write times.
      def delete_all_files : Nil
        @mutex.synchronize do
          @contents_by_storage_location.clear
          @last_write_by_location.clear
        end
      end
    end
  end
end
