module Gemma
  # Tracks one attachment outside Grant. Restoring a database value starts
  # with a clean attachment. A reference supplied by a client is verified.
  class FileAttachment
    getter attached_file : StoredFile?
    @previous_attachment : FileAttachment?

    # :nodoc:
    def self.uploader_for_attached_files : Gemma::Uploader.class
      Gemma::Uploader
    end

    # Loads a trusted database value without marking the attachment changed.
    def self.load_from_database_column(json : String?, **options) : self
      new(json ? StoredFile.from_json(json) : nil, **options)
    end

    def initialize(@attached_file : StoredFile? = nil, temporary_storage_name : String = "temporary", permanent_storage_name : String = "permanent")
      @temporary_storage_name = Settings.canonical_storage_name(temporary_storage_name)
      @permanent_storage_name = Settings.canonical_storage_name(permanent_storage_name)
    end

    # Uploads file contents or a multipart form part to temporary storage.
    def attach_new_upload(file_contents, **options) : StoredFile?
      replace_attached_file_with(upload_to_storage_named(@temporary_storage_name, file_contents, **options))
    end

    # Clears the attachment.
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
      unless reader.storage_written_to.does_file_exist_at?(storage_location)
        raise FileNotInTemporaryStorageError.new("no cached file #{storage_location.inspect}")
      end

      metadata = reader.read_metadata_of_file_stored_at(storage_location, original_filename: reference.metadata.original_filename)
      replace_attached_file_with(StoredFile.new(storage_location, @temporary_storage_name, metadata))
    end

    # :ditto:
    def attach_temporary_file_from_reference(reference : StoredFile) : StoredFile?
      metadata = TemporaryFileReference::MetadataGivenByClient.new(reference.original_filename)
      attach_temporary_file_from_reference(TemporaryFileReference.new(reference.storage_location, reference.storage_name, metadata))
    end

    # :ditto:
    def attach_temporary_file_from_reference(reference : String | Hash) : StoredFile?
      json = reference.is_a?(String) ? reference : reference.to_json
      attach_temporary_file_from_reference(TemporaryFileReference.parse_untrusted_json(json))
    end

    # :nodoc:
    def attach_form_value(form_value) : StoredFile?
      if form_value.is_a?(TemporaryFileReference) || form_value.is_a?(StoredFile) || form_value.is_a?(String) || form_value.is_a?(Hash)
        attach_temporary_file_from_reference(form_value)
      else
        attach_new_upload(form_value)
      end
    end

    # Stores a new upload and deletes the permanent file it replaced.
    def store_permanently_and_delete_replaced_file : Nil
      move_attached_file_to_permanent_storage if has_attached_file_changed? && is_file_in_temporary_storage?
      delete_replaced_file
      @previous_attachment = nil
    end

    # Copies the attachment to permanent storage and remembers the new location.
    def move_attached_file_to_permanent_storage(storage_name : String = @permanent_storage_name, **options) : StoredFile?
      if stored_file = attached_file
        @attached_file = upload_to_storage_named(storage_name, stored_file, **options)
      end
    end

    # Deletes the attached file from its storage.
    def delete_attached_file_from_storage : Nil
      attached_file.try &.delete_from_storage
    end

    # Returns the attached file or raises when the attachment is empty.
    def attached_file! : StoredFile
      attached_file || raise NoFileAttachedError.new("no file is attached")
    end

    # Replaces the attachment, remembering the previous value for cleanup.
    def replace_attached_file_with(stored_file : StoredFile?) : StoredFile?
      @previous_attachment = dup unless @attached_file == stored_file
      @attached_file = stored_file
    end

    # :nodoc:
    def restore_attached_file(stored_file : StoredFile?) : StoredFile?
      @attached_file = stored_file
    end

    # Returns the URL of the attachment when present.
    def url_of_attached_file(**options) : String?
      attached_file.try &.url(**options)
    end

    def has_attached_file_changed? : Bool
      !@previous_attachment.nil?
    end

    def has_an_attached_file? : Bool
      !attached_file.nil?
    end

    # The public API spells the storage question in full.
    # ameba:disable Naming/PredicateName
    def is_file_in_temporary_storage?(stored_file : StoredFile? = attached_file) : Bool
      stored_file.try(&.storage_name) == @temporary_storage_name
    end

    # The public API spells the storage question in full.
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

    private def delete_replaced_file : Nil
      if previous = @previous_attachment
        previous.delete_attached_file_from_storage unless previous.is_file_in_temporary_storage?
      end
    end
  end
end
