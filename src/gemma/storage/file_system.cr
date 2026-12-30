require "uri"
require "./base"

module Gemma
  module Storage
    # Stores files under a directory on the local filesystem. Every location is
    # resolved inside that directory: a location that would land outside it
    # (`../`, an absolute path, a NUL byte, or a symlink inside the
    # directory that points elsewhere) raises `Gemma::InvalidStorageLocationError`
    # before anything is read or written.
    #
    # The check runs before each operation, so a symlink created between
    # the check and the operation by someone with write access to the
    # directory is not caught; keep the storage directory writable only by
    # the app.
    class FileSystem < Storage::Base
      getter directory : String
      getter subdirectory : String?
      getter file_permissions : Int32
      getter directory_permissions : Int32
      getter? delete_empty_directories : Bool

      DEFAULT_FILE_PERMISSIONS      = 0o644
      DEFAULT_DIRECTORY_PERMISSIONS = 0o755

      # Initializes a storage for uploading to the filesystem.
      #
      # - *subdirectory*: a directory under *directory* that files go into; it is
      #   also the path `#url_of_file_at` returns.
      # - *file_permissions*: UNIX permissions for created files (default `0644`).
      # - *directory_permissions*: UNIX permissions for created directories
      #   (default `0755`).
      # - *delete_empty_directories*: delete directories that `#delete_file_at` leaves empty (default
      #   true). Turn it off if that causes too much filesystem load.
      #
      # Raises `ArgumentError` when *subdirectory* is not a plain relative path
      # (it holds `..`, a NUL byte, or is absolute after its leading `/`)
      # or when it resolves, through a symlink, outside *directory*.
      def initialize(@directory : String, @subdirectory : String? = nil, @delete_empty_directories : Bool = true, @file_permissions : Int32 = DEFAULT_FILE_PERMISSIONS, @directory_permissions : Int32 = DEFAULT_DIRECTORY_PERMISSIONS)
        validate_subdirectory
        unless Dir.exists?(absolute_storage_directory)
          Dir.mkdir_p(File.expand_path(directory), mode: directory_permissions)
          # Check the part of the subdirectory that exists before creating the
          # rest, so a symlink there never gets a directory made through it.
          unless does_subdirectory_stay_inside_directory?
            raise ArgumentError.new("FileSystem subdirectory #{subdirectory.inspect} resolves outside #{directory.inspect} through a symlink")
          end
          Dir.mkdir_p(absolute_storage_directory, mode: directory_permissions)
        end
        unless does_subdirectory_stay_inside_directory?
          raise ArgumentError.new("FileSystem subdirectory #{subdirectory.inspect} resolves outside #{directory.inspect} through a symlink")
        end
      end

      # The absolute directory files are stored in: *directory* plus
      # *subdirectory*.
      def absolute_storage_directory : String
        if subdirectory = relative_subdirectory
          File.expand_path(File.join(directory, subdirectory))
        else
          File.expand_path(directory)
        end
      end

      # Streams *file_contents* into the file at *storage_location*, creating directories as needed.
      def write_file(file_contents : IO, storage_location : String, metadata : FileMetadata = FileMetadata.new) : Nil
        file_path = prepare_path_for_write(storage_location)
        # Write beside the target and rename over it, so a failed upload
        # (an IO error, or `Gemma::FileExceedsMaximumSizeError` mid-stream) leaves any
        # existing file untouched and never exposes a partial one.
        staging_path = "#{file_path}.#{Random::Secure.hex(8)}.gemma-upload"
        begin
          File.write(staging_path, file_contents, perm: file_permissions)
          File.rename(staging_path, file_path)
        rescue error
          File.delete?(staging_path)
          raise error
        end
      end

      # Opens the file at *storage_location* for reading.
      def open_file_for_reading(storage_location : String) : IO
        File.open(absolute_path_of_file_at(storage_location), mode: "rb")
      rescue error : File::NotFoundError
        raise Gemma::FileNotFoundInStorageError.new("file #{storage_location.inspect} not found on storage", cause: error)
      end

      # Returns true if the file exists on the filesystem.
      def does_file_exist_at?(storage_location : String) : Bool
        File.exists?(absolute_path_of_file_at(storage_location))
      end

      # Returns the absolute path of the file at *storage_location*, which is always inside
      # `#absolute_storage_directory`. Raises `Gemma::InvalidStorageLocationError` for a location that
      # would resolve anywhere else, by its text (`../`) or through a
      # symlink.
      def absolute_path_of_file_at(storage_location : String) : String
        root = Path[absolute_storage_directory]
        if storage_location.empty? || storage_location.includes?('\0') || Path[storage_location].absolute?
          raise InvalidStorageLocationError.new("location #{storage_location.inspect} is not a relative path")
        end

        resolved = root.join(storage_location).normalize
        unless resolved.parents.includes?(root)
          raise InvalidStorageLocationError.new("location #{storage_location.inspect} resolves outside the storage directory")
        end

        unless does_subdirectory_stay_inside_directory?
          raise InvalidStorageLocationError.new("location #{storage_location.inspect}: the storage subdirectory leads outside #{directory.inspect} through a symlink")
        end
        ensure_real_path_inside(resolved, root, storage_location)
        resolved.to_s
      end

      # Returns a path for the file at *storage_location*. With a *subdirectory*, the path starts
      # at the subdirectory (so *directory* can be the app's `public` folder);
      # without one it is the absolute filesystem path. *host* is put in
      # front of the path when given.
      #
      # Each path segment is percent-encoded, so a location segment such as
      # `%2e%2e` stays a literal name in the URL instead of turning into `..`
      # when a browser decodes it.
      def url_of_file_at(storage_location : String, host : String? = nil, **options) : String
        file_path = Path[absolute_path_of_file_at(storage_location)]
        subdirectory = relative_subdirectory
        url_path = subdirectory ? Path["/"] / subdirectory / file_path.relative_to(absolute_storage_directory) : file_path
        encoded_path = url_path.parts.map_with_index { |part, index| index == 0 && part == "/" ? "" : URI.encode_path_segment(part) }.join('/')
        host ? host + encoded_path : encoded_path
      end

      # Deletes the file, and by default the directories it leaves empty.
      def delete_file_at(storage_location : String) : Nil
        file_path = absolute_path_of_file_at(storage_location)
        File.delete?(file_path)
        clean_empty_directories(file_path) if delete_empty_directories?
      end

      # Resolves symlinks along *resolved* (as far as it exists) and raises
      # `Gemma::InvalidStorageLocationError` unless the real path is inside the real
      # storage directory.
      private def ensure_real_path_inside(resolved : Path, root : Path, storage_location : String) : Nil
        real_root = Path[File.realpath(root)]
        existing = resolved
        until File.exists?(existing) || File.symlink?(existing)
          existing = existing.parent
        end

        real_existing = Path[File.realpath(existing)]
        unless real_existing == real_root || real_existing.parents.includes?(real_root)
          raise InvalidStorageLocationError.new("location #{storage_location.inspect} leads outside the storage directory through a symlink")
        end
      rescue error : File::Error
        raise InvalidStorageLocationError.new("location #{storage_location.inspect} could not be resolved", cause: error)
      end

      # Removes empty directories from *file_path*'s parent upward, stopping
      # at `#absolute_storage_directory`, which is never removed.
      private def clean_empty_directories(file_path : String) : Nil
        root = Path[absolute_storage_directory]
        # `Path#parents` lists the topmost directory first; walk from the
        # file's own directory upward.
        Path[file_path].parents.reverse_each do |directory_path|
          break unless directory_path.parents.includes?(root)
          break unless Dir.exists?(directory_path) && Dir.empty?(directory_path)

          Dir.delete(directory_path)
        end
      end

      # Returns the path for *storage_location* after creating its parent directories.
      private def prepare_path_for_write(storage_location : String) : String
        file_path = absolute_path_of_file_at(storage_location)
        Dir.mkdir_p(Path[file_path].dirname, mode: directory_permissions)
        file_path
      end

      private def validate_subdirectory : Nil
        subdirectory = relative_subdirectory
        return unless subdirectory

        list_of_segments = Path[subdirectory].parts
        if subdirectory.includes?('\0') || Path[subdirectory].absolute? || list_of_segments.includes?("..")
          raise ArgumentError.new("FileSystem subdirectory #{subdirectory.inspect} must be a relative path without `..`")
        end
      end

      # Whether the deepest existing directory along *subdirectory* resolves,
      # through any symlinks, inside *directory*. Checked at construction
      # and again before every operation, so a subdirectory replaced by a symlink
      # later is refused too.
      private def does_subdirectory_stay_inside_directory? : Bool
        return true unless relative_subdirectory

        real_directory = Path[File.realpath(File.expand_path(directory))]
        existing = Path[absolute_storage_directory]
        until File.exists?(existing) || File.symlink?(existing)
          existing = existing.parent
        end
        real_existing = Path[File.realpath(existing)]
        real_existing == real_directory || real_existing.parents.includes?(real_directory)
      rescue File::Error
        false
      end

      private def relative_subdirectory : String?
        if configured_prefix = subdirectory
          configured_prefix.lchop('/')
        end
      end
    end
  end
end
