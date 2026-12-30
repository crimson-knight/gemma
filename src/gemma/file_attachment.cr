module Gemma
  # Tracks one attachment outside Grant. Restoring a database value starts
  # with a clean attachment. A reference supplied by a client is verified.
  class FileAttachment
    getter attached_file : StoredFile?

    # Supplies default custom metadata for each new upload. Explicit fields
    # override these defaults, and Gemma reads built-in fields from the file.
    getter upload_context = {} of String => String
    @has_changed = false
    @owned_draft : StoredFile?
    @list_of_replaced_files = [] of StoredFile

    # :nodoc:
    def self.uploader_for_attached_files : Gemma::Uploader.class
      Gemma::Uploader
    end

    # Loads a trusted database value without marking the attachment changed.
    def self.load_from_database_column(json : String?, **options) : self
      new(json ? StoredFile.from_json(json) : nil, **options)
    end

    # Tracks the given file and the storages used for drafts and saved files.
    def initialize(@attached_file : StoredFile? = nil, temporary_storage_name : String = "temporary", permanent_storage_name : String = "permanent")
      @temporary_storage_name = Settings.canonical_storage_name(temporary_storage_name)
      @permanent_storage_name = Settings.canonical_storage_name(permanent_storage_name)
    end

    # :nodoc:
    def new_attachment_with_same_storages : self
      self.class.new(temporary_storage_name: @temporary_storage_name, permanent_storage_name: @permanent_storage_name)
    end

    # Uploads file contents or a multipart form part to temporary storage.
    def attach_new_upload(file_contents : Input, *, custom_metadata : Hash(String, String)? = nil, **options) : StoredFile? forall Input
      return attached_file if FileAttachment.empty_form_field?(file_contents)
      draft = upload_to_storage_named(@temporary_storage_name, file_contents, **options.merge({custom_metadata: metadata_for_new_upload(custom_metadata)}))
      replace_attached_file_with(draft)
      @owned_draft = draft
    end

    # :nodoc:
    def self.empty_form_field?(value : Input) : Bool forall Input
      if value.is_a?(String)
        value.blank?
      elsif value.responds_to?(:filename) && value.responds_to?(:file)
        filename = value.filename
        return false unless filename.nil? || filename.blank?
        contents = value.file
        begin
          contents.rewind
        rescue IO::Error
          # A stream gets one pass. Leave its first byte for the uploader.
          return false
        end
        begin
          contents.read_byte.nil?
        ensure
          contents.rewind
        end
      else
        false
      end
    end

    # Keeps the current attachment for a blank string. Otherwise verifies
    # the string as a JSON temporary file reference and returns the attached file.
    def attach_new_upload(file_contents : String) : StoredFile?
      attach_temporary_file_from_reference(file_contents)
    end

    private def metadata_for_new_upload(explicit : Hash(String, String)?) : Hash(String, String)
      fields = upload_context.reject { |key, _| FileMetadata::LIST_OF_KEYS_READ_FROM_THE_FILE.includes?(key) }
      fields.merge!(explicit) if explicit
      fields
    end

    # Clears the attachment and returns nil. Passing nil releases an owned
    # draft immediately and schedules a replaced permanent file for cleanup.
    def attach_new_upload(file_contents : Nil, **options) : StoredFile?
      replace_attached_file_with(nil)
    end

    # Verifies the location and reads metadata from the actual bytes.
    def attach_temporary_file_from_reference(reference : TemporaryFileReference) : StoredFile?
      unless reference.storage_name == @temporary_storage_name
        raise FileNotInTemporaryStorageError.new("expected a file in the #{@temporary_storage_name.inspect} storage, got #{reference.storage_name.inspect}")
      end

      storage_location = reference.storage_location
      unless TemporaryFileReference.is_valid_storage_location?(storage_location)
        raise InvalidStorageLocationError.new("#{storage_location.inspect} is not a location Gemma generates")
      end

      reader = self.class.uploader_for_attached_files.new(@temporary_storage_name)
      metadata = begin
        reader.read_metadata_of_file_stored_at(storage_location, original_filename: reference.metadata.original_filename)
      rescue error : FileNotFoundInStorageError
        raise FileNotInTemporaryStorageError.new("no cached file #{storage_location.inspect}", cause: error)
      end
      replace_attached_file_with(StoredFile.new(storage_location, @temporary_storage_name, metadata))
    end

    # :ditto:
    def attach_temporary_file_from_reference(reference : StoredFile) : StoredFile?
      metadata = TemporaryFileReference::MetadataGivenByClient.new(reference.original_filename)
      attach_temporary_file_from_reference(TemporaryFileReference.new(reference.storage_location, reference.storage_name, metadata))
    end

    # :ditto:
    def attach_temporary_file_from_reference(reference : String) : StoredFile?
      return attached_file if FileAttachment.empty_form_field?(reference)
      attach_temporary_file_from_reference(TemporaryFileReference.parse_untrusted_json(reference))
    end

    # :ditto:
    def attach_temporary_file_from_reference(reference : Hash(String, Field)) : StoredFile? forall Field
      attach_temporary_file_from_reference(reference.to_json)
    end

    # :nodoc:
    def attach_form_value(form_value : Input) : StoredFile? forall Input
      if form_value.is_a?(TemporaryFileReference) || form_value.is_a?(StoredFile) || form_value.is_a?(String) || form_value.is_a?(Hash)
        attach_temporary_file_from_reference(form_value)
      else
        attach_new_upload(form_value)
      end
    end

    # Stores a new upload and deletes the permanent file it replaced, at once.
    # To keep that file until a database row names the new one, call
    # `move_attached_file_to_permanent_storage`, save the row, then call this.
    def store_permanently_and_delete_replaced_file : Nil
      move_attached_file_to_permanent_storage if has_attached_file_changed? && is_file_in_temporary_storage?
      @list_of_replaced_files.reject! do |file|
        file.delete_from_storage unless file == attached_file
        true
      end
      @has_changed = false
    end

    # Copies the file to *storage_name* (permanent by default) and returns the
    # new attachment. The temporary copy stays in place until cleanup.
    def move_attached_file_to_permanent_storage(storage_name : String = @permanent_storage_name, **options) : StoredFile?
      if stored_file = attached_file
        promoted = upload_to_storage_named(storage_name, stored_file, **options)
        @list_of_replaced_files << stored_file if owns_draft? || !is_file_in_temporary_storage?
        @owned_draft = nil
        @attached_file = promoted
      end
    end

    # Deletes the stored bytes immediately and keeps the reference attached.
    # Does nothing when the attachment is empty.
    def delete_attached_file_from_storage : Nil
      attached_file.try &.delete_from_storage
    end

    # Returns the attached file or raises when the attachment is empty.
    def attached_file! : StoredFile
      attached_file || raise NoFileAttachedError.new("no file is attached")
    end

    # Replaces the attachment, remembering the previous value for cleanup.
    def replace_attached_file_with(stored_file : StoredFile?) : StoredFile?
      if @attached_file == stored_file
        @owned_draft = nil
        @has_changed = true if @attached_file.try(&.metadata) != stored_file.try(&.metadata)
        return @attached_file = stored_file
      end
      if previous = @attached_file
        @list_of_replaced_files << previous unless is_file_in_temporary_storage?
        release_owned_draft
      end
      @has_changed = true
      @attached_file = stored_file
    end

    # :nodoc:
    def restore_attached_file(stored_file : StoredFile?, *, owned : Bool = false) : StoredFile?
      @owned_draft = owned ? stored_file : nil
      @list_of_replaced_files.clear
      @has_changed = false
      @attached_file = stored_file
    end

    # :nodoc:
    def owns_draft? : Bool
      !@owned_draft.nil? && @owned_draft == attached_file
    end

    # :nodoc:
    def release_owned_draft : Nil
      if draft = @owned_draft
        draft.delete_from_storage
        @owned_draft = nil
      end
    end

    # Grant holds the draft until commit and owns the undo entry.
    # :nodoc:
    def promote_for_record : StoredFile
      promoted = upload_to_storage_named(@permanent_storage_name, attached_file!)
      restore_attached_file(promoted)
      promoted
    end

    # Returns the URL of the attachment when present.
    def url_of_attached_file(**options) : String?
      attached_file.try &.url(**options)
    end

    # Returns whether the attachment has changed since loading or finalizing it.
    def has_attached_file_changed? : Bool
      @has_changed
    end

    # Returns whether an attached file reference is present.
    def has_an_attached_file? : Bool
      !attached_file.nil?
    end

    # Returns whether the given file (by default the attachment) names the temporary storage.
    # ameba:disable Naming/PredicateName
    def is_file_in_temporary_storage?(stored_file : StoredFile? = attached_file) : Bool
      stored_file.try(&.storage_name) == @temporary_storage_name
    end

    # Returns whether the given file (by default the attachment) names the permanent storage.
    # ameba:disable Naming/PredicateName
    def is_file_in_permanent_storage?(stored_file : StoredFile? = attached_file) : Bool
      stored_file.try(&.storage_name) == @permanent_storage_name
    end

    # Serializes the current attachment for a text column.
    def json_for_database_column : String?
      attached_file.try &.to_json
    end

    private def upload_to_storage_named(storage_name : String, file_contents, **options) : StoredFile
      self.class.uploader_for_attached_files.upload_to_storage_named(storage_name, file_contents, **options)
    end
  end
end
