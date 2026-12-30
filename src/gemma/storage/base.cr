module Gemma
  module Storage
    # The contract every storage implements. A storage only ever receives an
    # `IO` to read from; the uploader opens a `StoredFile` source and
    # streams it, so no storage needs to know about other storages.
    abstract class Base
      # All adapters accept the same relative locations. FileSystem also
      # checks the resolved path against its actual storage root.
      private def validate_storage_location(storage_location : String) : Nil
        if storage_location.empty? || storage_location.includes?('\0') || Path[storage_location].absolute?
          raise InvalidStorageLocationError.new("location #{storage_location.inspect} is not a relative path")
        end
        normalized = Path[storage_location].normalize.to_s
        if normalized == "." || normalized == ".." || normalized.starts_with?("../")
          raise InvalidStorageLocationError.new("location #{storage_location.inspect} resolves outside the storage directory")
        end
      end

      # Deletes expired uploads when used as temporary storage.
      def delete_files_modified_before(cutoff : Time) : UInt64
        raise Gemma::Error.new("temporary storage #{self.class} does not support deleting files by age")
      end

      # Copies everything *file_contents* has left into the location *storage_location*. *metadata*
      # describes the file (a storage may turn `filename` and `mime_type`
      # into headers). The storage never closes *file_contents*.
      #
      # When reading *file_contents* raises (an IO error, or `Gemma::FileExceedsMaximumSizeError` from
      # the uploader's size limit), the storage writes nothing at *storage_location*: a
      # file already there stays as it was and no partial file appears. The
      # built-in storages stage the bytes first and publish them only once
      # *file_contents* is fully read.
      abstract def write_file(file_contents : IO, storage_location : String, metadata : FileMetadata = FileMetadata.new) : Nil

      # Returns the file at *storage_location* opened for reading. The caller closes it.
      # Raises `Gemma::FileNotFoundInStorageError` when there is no such file.
      abstract def open_file_for_reading(storage_location : String) : IO

      # Returns a URL to the file at *storage_location*; storages document the options
      # they accept.
      abstract def url_of_file_at(storage_location : String, **options) : String

      # Returns whether a file exists at *storage_location*.
      abstract def does_file_exist_at?(storage_location : String) : Bool

      # Deletes the file at *storage_location*. Deleting a missing file is not an error.
      abstract def delete_file_at(storage_location : String) : Nil
    end
  end
end
