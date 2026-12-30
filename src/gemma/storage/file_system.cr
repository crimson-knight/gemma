require "uri"
require "./base"

module Gemma
  module Storage
    # Stores files under a directory on the local filesystem. Rejects paths
    # that escape the directory and every symlink below it, including links
    # to other files in the same storage.
    #
    # The check runs before each operation, so a symlink created between
    # the check and the operation by someone with write access to the
    # directory is not caught; keep the storage directory writable only by
    # the app.
    class FileSystem < Storage::Base
      getter directory : String
      getter subdirectory : String?
      getter file_permissions : UInt16
      getter directory_permissions : UInt16
      getter? delete_empty_directories : Bool

      DEFAULT_FILE_PERMISSIONS      = 0o644_u16
      DEFAULT_DIRECTORY_PERMISSIONS = 0o755_u16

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
      # or when it contains a symlink.
      def initialize(@directory : String, @subdirectory : String? = nil, @delete_empty_directories : Bool = true, @file_permissions : UInt16 = DEFAULT_FILE_PERMISSIONS, @directory_permissions : UInt16 = DEFAULT_DIRECTORY_PERMISSIONS)
        @absolute_directory = File.expand_path(directory)
        @absolute_storage_directory = File.expand_path(relative_subdirectory || ".", @absolute_directory)
        validate_subdirectory
        unless Dir.exists?(absolute_storage_directory)
          make_directory(@absolute_directory)
          # Check the part of the subdirectory that exists before creating the
          # rest, so a symlink there never gets a directory made through it.
          if subdirectory_contains_symlink?
            raise ArgumentError.new("FileSystem subdirectory #{subdirectory.inspect} contains a symlink")
          end
          make_directory(absolute_storage_directory)
        end
        if subdirectory_contains_symlink?
          raise ArgumentError.new("FileSystem subdirectory #{subdirectory.inspect} contains a symlink")
        end
      end

      # The absolute directory files are stored in: *directory* plus
      # *subdirectory*.
      getter absolute_storage_directory : String

      # Counts regular files removed without following links.
      def delete_files_modified_before(cutoff : Time) : UInt64
        return 0_u64 if subdirectory_contains_symlink?
        remove_expired_files(absolute_storage_directory, cutoff)
      end

      private def remove_expired_files(folder : String, cutoff : Time) : UInt64
        count = 0_u64
        return count if File.symlink?(folder)
        Dir.each_child(folder) do |child|
          path = File.join(folder, child)
          next unless entry_info = File.info?(path, follow_symlinks: false)
          if entry_info.directory?
            count += remove_expired_files(path, cutoff)
            remove_empty_directory(path) if delete_empty_directories?
          elsif entry_info.file? && entry_info.modification_time < cutoff && File.delete?(path)
            count += 1
          end
        end
        count
      rescue File::NotFoundError
        count || 0_u64
      end

      # Returns once the file and its name are on the disk, so a row saved
      # afterward never names bytes that a power cut can take away. When only a
      # folder fails to reach the disk, the write raises and the complete file
      # stays: it may have replaced one that a row names.
      # Retries the open only. Once copying starts the input may not rewind.
      def write_file(file_contents : IO, storage_location : String, metadata : FileMetadata = FileMetadata.new) : Nil
        file_path, staging = open_staging_file(storage_location)
        begin
          begin
            IO.copy(file_contents, staging)
            staging.fsync
          ensure
            staging.close
          end
          File.rename(staging.path, file_path)
          flush_directories_above(file_path)
        rescue error
          File.delete?(staging.path)
          raise error
        end
      end

      # Another upload may have just made any of these folders, so each one up
      # to the storage directory is flushed.
      private def flush_directories_above(file_path : String) : Nil
        root = Path[absolute_storage_directory]
        Path[file_path].parents.reverse_each do |folder|
          flush_directory(folder.to_s)
          break if folder == root
        end
      end

      # Makes *path* with its parents, and puts each new name on the disk.
      private def make_directory(path : String) : Nil
        list_of_new_directories = (Path[path].parents << Path[path]).reject { |folder| Dir.exists?(folder) }
        Dir.mkdir_p(path, mode: directory_permissions.to_i32)
        list_of_new_directories.reverse_each { |folder| flush_directory(folder.dirname) }
      end

      # Puts the names in *folder* on the disk. Some file systems have no such
      # step, and a folder may be closed to reading; an upload works there as
      # well. Windows opens no folder as a file.
      private def flush_directory(folder : String) : Nil
        {% unless flag?(:win32) %}
          begin
            File.open(folder, &.fsync)
          rescue error : IO::Error
            raise error unless error.os_error.in?(Errno::EINVAL, Errno::EACCES, Errno.new(LibC::ENOTSUP))
          end
        {% end %}
      end

      private def open_staging_file(storage_location : String) : {String, File}
        3.times do |attempt|
          destination = prepare_path_for_write(storage_location)
          staging = "#{destination}.#{Random::Secure.hex(8)}.gemma-upload"
          return {destination, File.open(staging, "wb", perm: file_permissions.to_i32)}
        rescue error : File::NotFoundError | InvalidStorageLocationError
          raise error unless error.is_a?(File::NotFoundError) || error.cause.is_a?(File::NotFoundError)
          raise error if attempt == 2
        end
        raise FileNotFoundInStorageError.new("could not create the folder for #{storage_location.inspect}")
      end

      # Opens the file at *storage_location* for reading.
      def open_file_for_reading(storage_location : String) : IO
        path = absolute_path_of_file_at(storage_location)
        raise FileNotFoundInStorageError.new("file #{storage_location.inspect} not found on storage") unless File.info(path).file?
        File.open(path, mode: "rb")
      rescue error : File::NotFoundError
        raise Gemma::FileNotFoundInStorageError.new("file #{storage_location.inspect} not found on storage", cause: error)
      end

      # Returns true if the file exists on the filesystem.
      def does_file_exist_at?(storage_location : String) : Bool
        File.file?(absolute_path_of_file_at(storage_location))
      end

      # Returns the absolute path inside the storage directory. Raises
      # InvalidStorageLocationError for an escape or any symlink below the root.
      def absolute_path_of_file_at(storage_location : String) : String
        root = Path[absolute_storage_directory]
        validate_storage_location(storage_location)
        resolved = root.join(storage_location).normalize
        unless resolved.parents.includes?(root)
          raise InvalidStorageLocationError.new("location #{storage_location.inspect} resolves outside the storage directory")
        end

        if subdirectory_contains_symlink?
          raise InvalidStorageLocationError.new("location #{storage_location.inspect}: the storage subdirectory contains a symlink")
        end
        if contains_symlink?(root, resolved)
          raise InvalidStorageLocationError.new("location #{storage_location.inspect} contains a symlink")
        end
        resolved.to_s
      end

      # Returns a path starting at *subdirectory*, prefixed by *host* if given.
      # With a nil *subdirectory*, the address contains the absolute filesystem
      # path for server use only. Keep it out of pages, even with a host.
      #
      # Each path segment is percent-encoded, so a location segment such as
      # `%2e%2e` stays a literal name in the URL instead of turning into `..`
      # when a browser decodes it.
      def url_of_file_at(storage_location : String, host : String? = nil, **options) : String
        file_path = Path[absolute_path_of_file_at(storage_location)]
        subdirectory = relative_subdirectory
        url_path = subdirectory ? Path["/"] / subdirectory / file_path.relative_to(absolute_storage_directory) : file_path
        encoded_path = url_path.parts.map_with_index { |part, index| index == 0 && part == "/" ? "" : URI.encode_path_segment(part) }.join('/')
        host ? host.rstrip('/') + encoded_path : encoded_path
      end

      # Deletes the file, and by default the directories it leaves empty.
      def delete_file_at(storage_location : String) : Nil
        file_path = absolute_path_of_file_at(storage_location)
        File.delete?(file_path)
        clean_empty_directories(file_path) if delete_empty_directories?
      end

      # Check parents before children, including the leaf and dangling links.
      private def contains_symlink?(root : Path, resolved : Path) : Bool
        current = root
        resolved.relative_to(root).parts.any? do |part|
          current = current.join(part)
          File.symlink?(current)
        end
      end

      # Removes empty directories from *file_path*'s parent upward, stopping
      # at `#absolute_storage_directory`, which is never removed.
      private def clean_empty_directories(file_path : String) : Nil
        root = Path[absolute_storage_directory]
        # `Path#parents` lists the topmost directory first; walk from the
        # file's own directory upward.
        Path[file_path].parents.reverse_each do |directory_path|
          break unless directory_path.parents.includes?(root)
          break unless remove_empty_directory(directory_path.to_s)
        end
      end

      private def remove_empty_directory(path : String) : Bool
        return false unless Dir.empty?(path)
        Dir.delete(path)
        true
      rescue error : File::Error
        # Another writer can remove the folder or fill it between calls.
        raise error if Dir.exists?(path) && Dir.empty?(path)
        false
      end

      # Returns the path for *storage_location* after creating its parent directories.
      private def prepare_path_for_write(storage_location : String) : String
        file_path = absolute_path_of_file_at(storage_location)
        Dir.mkdir_p(Path[file_path].dirname, mode: directory_permissions.to_i32)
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

      # Check again on each operation in case a directory was replaced.
      private def subdirectory_contains_symlink? : Bool
        return false unless relative_subdirectory
        contains_symlink?(Path[@absolute_directory], Path[absolute_storage_directory])
      end

      private def relative_subdirectory : String?
        if configured_prefix = subdirectory
          configured_prefix.lchop('/')
        end
      end
    end
  end
end
