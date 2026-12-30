module Gemma
  # The base uploader. An app's uploaders subclass it, override its methods
  # (`maximum_file_size_in_bytes`, `generate_storage_location_for`, `read_custom_metadata_from`) and include plugin
  # modules:
  #
  # ```
  # class AvatarUploader < Gemma::Uploader
  #   include Gemma::UploaderFeatures::RecordImageDimensions
  #
  #   def maximum_file_size_in_bytes : UInt64?
  #     5_000_000_u64
  #   end
  # end
  #
  # AvatarUploader.upload_to_storage_named("permanent", file_contents).metadata.width_in_pixels # => 300
  # ```
  class Uploader
    # Uploads *file_contents* to the storage named *storage_name*. See `#upload_file`.
    def self.upload_to_storage_named(storage_name : String, file_contents : Input, **options) : StoredFile forall Input
      new(storage_name).upload_file(file_contents, **options)
    end

    # The base uploader's attacher.
    class FileAttachment < Gemma::FileAttachment
    end

    # Each uploader gets its own `FileAttachment` subclass, which uploads with it.
    macro inherited
      support_previous_uploader_hooks
      class FileAttachment < Gemma::FileAttachment
         # :nodoc:
        def self.uploader_for_attached_files : Gemma::Uploader.class
          {{ @type }}
        end
      end
    end

    getter storage_name : String

    def initialize(storage_name : String)
      @storage_name = Settings.canonical_storage_name(storage_name)
    end

    # Returns the storage this uploader writes to.
    def storage_written_to : Storage::Base
      Gemma.find_storage_named(storage_name)
    end

    # The largest upload this uploader accepts, in bytes, or nil for no
    # limit. Override it in an uploader:
    #
    # ```
    # class AvatarUploader < Gemma::Uploader
    #   def maximum_file_size_in_bytes : UInt64?
    #     5_000_000_u64
    #   end
    # end
    # ```
    def maximum_file_size_in_bytes : UInt64?
      nil
    end

    # Streams *file_contents* to this uploader's storage and returns the stored file.
    #
    # Gemma reads the first bytes to detect the MIME type (and, with
    # plugins, dimensions), counts the bytes as they stream, and raises
    # `Gemma::FileExceedsMaximumSizeError` past *maximum_file_size_in_bytes*, leaving nothing in storage. It
    # never rewinds, closes or deletes *file_contents*, so a pipe or a request body
    # works and the caller still owns *file_contents* afterwards.
    #
    # - *original_filename*: the client's filename (otherwise read from the IO's
    #   `original_filename` or `path`); it is sanitized.
    # - *content_type_declared_by_client*: the client's `Content-Type`, recorded as
    #   `custom_metadata["declared_content_type"]`. The opt-in declared-type tool
    #   checks this claim only when the sniffer has no answer.
    # - *custom_metadata*: custom fields. Only `filename` and custom keys are taken;
    #   `size`, `mime_type`, `width` and `height` always come from the bytes.
    # - *storage_location*: where to store it; by default a random name with an
    #   extension that matches the detected type.
    #
    # ```
    # uploader.upload_file(file_contents)
    # uploader.upload_file(file_contents, original_filename: "photo.jpg", custom_metadata: {"album" => "trips"})
    # ```
    def upload_file(file_contents : IO, *, storage_location : String? = nil, original_filename : String? = nil, content_type_declared_by_client : String? = nil, custom_metadata : Hash(String, String)? = nil, maximum_file_size_in_bytes : UInt64? = size_limit_for_upload) : StoredFile
      upload_stream(file_contents, storage_location, original_filename || Gemma.original_filename_given_by_client(file_contents), content_type_declared_by_client, custom_metadata, maximum_file_size_in_bytes)
    end

    private def upload_stream(file_contents : IO, storage_location : String?, original_filename_given_by_client : String?, content_type_declared_by_client : String?, custom_metadata : Hash(String, String)?, maximum_file_size_in_bytes : UInt64?) : StoredFile
      body = SizeLimitedIO.new(file_contents, maximum_file_size_in_bytes)
      first_bytes_of_file = Gemma.read_first_bytes_of(body, NUMBER_OF_BYTES_READ_TO_DETECT_THE_FILE_TYPE)
      client_metadata = FileMetadata.new(original_filename: Filename.remove_unsafe_characters_from(original_filename_given_by_client))
      declared = content_type_declared_by_client || Gemma.content_type_declared_by_client(file_contents)
      if declared && (media_type_without_parameters = Gemma.media_type_without_parameters(declared))
        client_metadata.custom_metadata["declared_content_type"] = media_type_without_parameters
      end
      client_metadata = merge_caller_metadata(client_metadata, custom_metadata)
      extracted = analyze(first_bytes_of_file, client_metadata)
      store_stream(ReplayFirstBytesThenRestIO.new(first_bytes_of_file, body), storage_location || unique_location_for_upload(extracted), extracted, body)
    end

    # Copies *file_contents* (a file on another storage) to this uploader's
    # storage. Its bytes are analyzed again, as for any upload; only its
    # original filename and custom fields carry over.
    def upload_file(file_contents : StoredFile, *, storage_location : String? = nil, custom_metadata : Hash(String, String)? = nil, maximum_file_size_in_bytes : UInt64? = size_limit_for_upload) : StoredFile
      source_io = file_contents.storage_holding_this_file.open_file_for_reading(file_contents.storage_location)
      begin
        fields = file_contents.metadata.custom_metadata
        fields = fields.merge(custom_metadata) if custom_metadata
        upload_stream(source_io, storage_location, file_contents.original_filename, nil, fields, maximum_file_size_in_bytes)
      ensure
        source_io.close
      end
    end

    # Uploads a multipart part: anything shaped like `Amber::Router::File`
    # (`#file`, `#filename`, `#headers`). The client's original filename
    # and `Content-Type` come from the part, not from the tempfile's name.
    def upload_file(file_contents : Input, *, storage_location : String? = nil, custom_metadata : Hash(String, String)? = nil, maximum_file_size_in_bytes : UInt64? = size_limit_for_upload) : StoredFile forall Input
      upload_stream(file_contents.file, storage_location, file_contents.filename, file_contents.headers["Content-Type"]?, custom_metadata, maximum_file_size_in_bytes)
    end

    # Returns the metadata of the file already stored at *storage_location* on this
    # uploader's storage, read from the stored bytes. *original_filename* is recorded
    # as the original filename; nothing else is taken from the caller.
    def read_metadata_of_file_stored_at(storage_location : String, original_filename : String? = nil) : FileMetadata
      stored_io = storage_written_to.open_file_for_reading(storage_location)
      begin
        body = SizeLimitedIO.new(stored_io, size_limit_for_upload)
        first_bytes_of_file = Gemma.read_first_bytes_of(body, NUMBER_OF_BYTES_READ_TO_DETECT_THE_FILE_TYPE)
        metadata = analyze(first_bytes_of_file, FileMetadata.new(original_filename: Filename.remove_unsafe_characters_from(original_filename)))
        drain_remaining_bytes(body)
        metadata.size_in_bytes = body.bytes_read
        metadata
      ensure
        stored_io.close
      end
    end

    # Generates a location with 32 random hex characters, plus an extension
    # that matches the detected MIME type. Override it to choose your own.
    def generate_storage_location_for(metadata : FileMetadata) : String
      basename = random_name_for_upload
      extension = location_extension(metadata)
      extension ? "#{basename}.#{extension}" : basename
    end

    # 32 hex characters from the system's secure random source.
    def generate_random_file_name : String
      Random::Secure.hex(16)
    end

    # Fills *metadata* from the upload's first bytes (*first_bytes_of_file*, at most
    # `NUMBER_OF_BYTES_READ_TO_DETECT_THE_FILE_TYPE`). *metadata* arrives holding the client's filename,
    # declared content type and custom fields. The base uploader detects
    # the MIME type; plugins add to it and call `super`.
    def read_metadata_from(first_bytes_of_file : Bytes, metadata : FileMetadata) : FileMetadata
      metadata.mime_type = mime_type_for_upload(first_bytes_of_file, metadata)
      metadata
    end

    # Custom fields to store with each upload, computed from its first bytes
    # (*first_bytes_of_file*, at most `NUMBER_OF_BYTES_READ_TO_DETECT_THE_FILE_TYPE`) and *metadata*, a copy of everything
    # found before it (plugins included, so `width` is set for an image with
    # `RecordImageDimensions`). Override it in an uploader; the base uploader adds
    # none. Built-in fields (`size`, `mime_type`, `width`, `height`,
    # `original_filename`) come from the file: returning them, or changing them on
    # the copy, has no effect.
    #
    # ```
    # class DocumentUploader < Gemma::Uploader
    #   def read_custom_metadata_from(first_bytes_of_file : IO, metadata : Gemma::FileMetadata) : Hash(String, String)
    #     {"first_line" => first_bytes_of_file.gets || ""}
    #   end
    # end
    # ```
    def read_custom_metadata_from(first_bytes_of_file : IO, metadata : FileMetadata) : Hash(String, String)
      Hash(String, String).new
    end

    # Detects the MIME type from the first bytes with the built-in
    # magic-byte sniffer. UploaderFeatures may override it.
    def detect_mime_type_from(first_bytes_of_file : Bytes, metadata : FileMetadata) : String?
      FileTypeDetection::DetectMimeTypeFromFirstBytes.mime_type(first_bytes_of_file)
    end

    # The built-in generator already supplies a random part. Give custom
    # names the same protection, including simultaneous writes to one stem.
    private def unique_location_for_upload(metadata : FileMetadata) : String
      proposed = location_for_upload(metadata)
      {% unless ([@type] + @type.ancestors).any? { |ancestor| ancestor < Gemma::Uploader && ancestor.methods.any? { |method| ["generate_location", "generate_storage_location_for", "generate_uid", "generate_random_file_name"].includes?(method.name.stringify) } } %}
        return proposed
      {% end %}
      extension = File.extname(proposed)
      "#{proposed.chomp(extension)}-#{Random::Secure.hex(16)}#{extension}"
    end

    private def store_stream(file_contents : IO, storage_location : String, metadata : FileMetadata, body : SizeLimitedIO) : StoredFile
      # A storage writes nothing at *storage_location* when its write raises (see
      # `Storage::Base#write_file`), so a `FileExceedsMaximumSizeError` needs no cleanup here.
      # Deleting by storage_location could remove a file another writer stored there
      # in the meantime.
      storage_written_to.write_file(file_contents, storage_location, metadata)

      stored_metadata = metadata
      stored_metadata.custom_metadata = metadata.custom_metadata.dup
      stored_metadata.size_in_bytes = body.bytes_read
      StoredFile.new(storage_location, storage_name, stored_metadata)
    end

    # Takes the caller's `original_filename` and custom fields; drops built-in fields,
    # which only the bytes may set.
    private def merge_caller_metadata(metadata : FileMetadata, caller_metadata : Hash(String, String)?) : FileMetadata
      return metadata unless caller_metadata

      caller_metadata.each do |key, value|
        if key == "filename" && !metadata.original_filename
          metadata.original_filename = Filename.remove_unsafe_characters_from(value)
        elsif FileMetadata::LIST_OF_KEYS_READ_FROM_THE_FILE.includes?(key)
          Log.debug { "ignored caller metadata #{key.inspect}: Gemma reads it from the file" }
        else
          metadata.custom_metadata[key] = value
        end
      end
      metadata
    end

    # The extension for a generated location: the client's extension when
    # it is a usual one for the detected type, else the type's canonical
    # extension. An unknown type gets none, so an upload of unknown content
    # can never be stored as `.html`.
    private def location_extension(metadata : FileMetadata) : String?
      mime_type = metadata.mime_type
      return unless mime_type

      client_extension = metadata.original_filename.try { |name| File.extname(name).lchop('.').downcase }
      if client_extension && Filename.safe_extension?(client_extension) && FileTypeDetection::DetectMimeTypeFromFirstBytes.extension_matches?(client_extension, mime_type)
        client_extension
      else
        FileTypeDetection::DetectMimeTypeFromFirstBytes.extension_for(mime_type)
      end
    end

    # Runs the analyzers (`read_metadata_from`, with plugins), then adds the
    # uploader's `read_custom_metadata_from`.
    private def analyze(first_bytes_of_file : Bytes, metadata : FileMetadata) : FileMetadata
      extracted = metadata_for_upload(first_bytes_of_file, metadata)
      view = extracted
      view.custom_metadata = extracted.custom_metadata.dup
      add_custom_metadata(extracted, custom_fields_for_upload(IO::Memory.new(first_bytes_of_file, writable: false), view))
      extracted
    end

    private def add_custom_metadata(metadata : FileMetadata, fields : Hash(String, String)) : Nil
      fields.each do |key, value|
        if FileMetadata::LIST_OF_KEYS_READ_FROM_THE_FILE.includes?(key)
          Log.warn { "#{self.class}#read_custom_metadata_from returned #{key.inspect}, which Gemma reads from the file; ignored" }
        else
          metadata.custom_metadata[key] ||= value
        end
      end
    end

    private def drain_remaining_bytes(file_contents : IO) : Nil
      buffer = Bytes.new(64 * 1024)
      while file_contents.read(buffer) > 0
      end
    end
  end
end
