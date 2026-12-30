require "log"

require "./gemma/error"
require "./gemma/file_metadata"
require "./gemma/filename"
require "./gemma/replay_first_bytes_then_rest_io"
require "./gemma/file_type_detection/*"
require "./gemma/settings"
require "./gemma/storage/*"
require "./gemma/file_attachment"
require "./gemma/stored_file"
require "./gemma/uploader"
require "./gemma/run_file_analysis_command"
require "./gemma/uploader_features/*"
require "./gemma/temporary_file_reference"

# File attachments for Crystal apps: uploaders stream files to named
# storages, record what the bytes are, and attach them to models.
#
# ```
# Gemma.configure do |config|
#   config.temporary_storage = Gemma::Storage::FileSystem.new("uploads", subdirectory: "temporary")
#   config.permanent_storage = Gemma::Storage::FileSystem.new("uploads", subdirectory: "permanent")
# end
#
# Gemma.upload_to_permanent_storage(file_contents) # => #<Gemma::StoredFile>
# ```
module Gemma
  # Gemma's log source ("gemma"). Gemma never configures logging itself;
  # the app's `Log.setup` decides where these entries go.
  Log = ::Log.for(self)

  # Returns Gemma's settings, shared by every uploader.
  def self.settings : Settings
    SHARED_SETTINGS
  end

  # Yields the settings for configuration at boot.
  #
  # ```
  # Gemma.configure do |config|
  #   config.permanent_storage = Gemma::Storage::FileSystem.new("uploads")
  # end
  # ```
  def self.configure(& : Settings ->) : Nil
    yield settings
  end

  # Returns the configured storage or raises if the name is unknown.
  def self.find_storage_named(storage_name : String) : Storage::Base
    settings.storage_named?(storage_name) || raise StorageNotConfiguredError.new("storage #{storage_name.inspect} isn't registered")
  end

  # Deletes temporary files strictly older than the given age.
  def self.delete_temporary_files_older_than(age : Time::Span) : UInt64
    raise ArgumentError.new("age must be nonnegative") if age < Time::Span.zero
    find_storage_named("temporary").delete_files_modified_before(Time.utc - age)
  end

  # :nodoc:
  def self.remove_temporary_file(file : File) : Nil
    file.close
  ensure
    File.delete?(file.path)
  end

  # Uploads the file to a configured storage.
  def self.upload_to_storage_named(storage_name : String, file_contents : Input, **options) : StoredFile forall Input
    Uploader.upload_to_storage_named(storage_name, file_contents, **options)
  end

  # Holds the file until its record is saved.
  def self.upload_to_temporary_storage(file_contents : Input, **options) : StoredFile forall Input
    upload_to_storage_named("temporary", file_contents, **options)
  end

  # Stores a file permanently.
  def self.upload_to_permanent_storage(file_contents : Input, **options) : StoredFile forall Input
    upload_to_storage_named("permanent", file_contents, **options)
  end

  # Loads a `StoredFile` from the JSON Gemma stored. Only for trusted
  # data such as a database column; a client's JSON goes through
  # `Gemma::FileAttachment#attach_temporary_file_from_reference`, which verifies it.
  def self.load_stored_file_from_trusted_json(json : String) : StoredFile
    StoredFile.from_json(json)
  end

  # Yields *file_contents* if it is already a file, or else a tempfile holding what
  # is left of *file_contents*, deleted after the block.
  #
  # ```
  # Gemma.with_temporary_copy_of(file_contents, &.path)
  # ```
  def self.with_temporary_copy_of(file_contents : IO, & : File -> T) : T forall T
    if file_contents.is_a?(File)
      yield file_contents
    else
      file = File.tempfile("gemma-file")
      begin
        IO.copy(file_contents, file)
        file.rewind
        yield file
      ensure
        remove_temporary_file(file)
      end
    end
  end

  def self.with_temporary_copy_of(file_contents : StoredFile, & : File -> T) : T forall T
    file_contents.download_to_temporary_file do |tempfile|
      yield tempfile
    end
  end

  # Logs *message* as a warning on Gemma's log source.
  # :nodoc:
  def self.log_warning(message : String) : Nil
    Log.warn { message }
  end

  # The client's filename for *file_contents*: its `original_filename` (multipart
  # parts and similar wrappers), or else the basename of its `path`.
  # :nodoc:
  def self.original_filename_given_by_client(file_contents : IO) : String?
    if file_contents.responds_to?(:original_filename)
      file_contents.original_filename.try(&.to_s)
    elsif file_contents.responds_to?(:path)
      # Some IO types report a nilable path.
      if file_path = file_contents.path
        File.basename(file_path.to_s)
      end
    end
  end

  # The client's declared `Content-Type` for *file_contents*, without parameters.
  # :nodoc:
  def self.content_type_declared_by_client(file_contents : IO) : String?
    return unless file_contents.responds_to?(:content_type)

    declared = file_contents.content_type
    media_type_without_parameters(declared.to_s) if declared
  end

  # The media type of a `Content-Type` value, lowercased and without
  # parameters: `"Text/Plain; charset=utf-8"` gives `"text/plain"`.
  # :nodoc:
  def self.media_type_without_parameters(content_type : String) : String?
    content_type.split(';').first.strip.downcase.presence
  end
end

require "./gemma/names_before_version_0_8/settings"
require "./gemma/names_before_version_0_8/uploader"
require "./gemma/names_before_version_0_8/stored_file"
require "./gemma/names_before_version_0_8/gemma"
require "./gemma/names_before_version_0_8/file_attachment"
require "./gemma/names_before_version_0_8/storage"
require "./gemma/names_before_version_0_8/uploader_features"
require "./gemma/names_before_version_0_8/errors"
