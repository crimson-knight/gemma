module Gemma
  module Storage
    # The contract every storage implements. A storage only ever receives an
    # `IO` to read from; the uploader opens a `StoredFile` source and
    # streams it, so no storage needs to know about other storages.
    abstract class Base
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
