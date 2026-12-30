# Upgrading Gemma to 0.8.0

## Configure storage

Assign the two common adapters directly. Register a third adapter with `register_additional_storage_named`. The names `temporary`, `permanent`, `cache` and `store` belong to the two built-in roles. Registering any of them raises `ArgumentError`. Keep the directories, bucket names and prefixes you already use so existing files remain reachable.

## Read existing columns

New files use `temporary` and `permanent` in the existing `storage_key` field. Gemma reads the earlier `cache` and `store` values in JSON and YAML, including lists. An unrelated save preserves the original text. Keep your TEXT columns and their names.

## Choose one operation

Use `remove_photo` to clear a picture explicitly. Assigning `nil` still clears it. For a client reference, call `attach_temporary_file_from_reference`. For new contents, call `attach_new_upload`. To keep the upload, call `store_permanently_and_delete_replaced_file`. The table also lists the single spelling for each operation that previously had two names.

## Public names

In generated names, substitute your field names for `photo`, `documents` and `document`. Method names following a hash belong to instances. The settings object is yielded by `Gemma.configure`.

## 1. Settings and storages

| Before | After | Notes |
| --- | --- | --- |
| `config.storages["cache"] =` | `config.temporary_storage =` | holds an upload until its record is saved |
| `config.storages["store"] =` | `config.permanent_storage =` | holds the files of saved records |
| `config.storages["archive"] = storage` | `config.register_additional_storage_named("archive", storage)` | for apps with a third place; the two above cover the rest |
| `Gemma.find_storage(name)` | `Gemma.find_storage_named(storage_name)` |  |
| `SETTINGS` | `SHARED_SETTINGS` | Internal. |
| `SNIFF_BYTES` | `NUMBER_OF_BYTES_READ_TO_DETECT_THE_FILE_TYPE` |  |

## 2. Model (Grant)

| Before | After | Notes |
| --- | --- | --- |
| `Gemma::Grant::Attachable` | `Gemma::Grant::ModelWithAttachedFiles` |  |
| `has_one_attached :photo, uploader:` | `has_one_attached_file :photo, uploaded_with:` | column stays photo_data |
| `has_many_attached :documents, uploader:, singular:` | `has_many_attached_files :documents, uploaded_with:, name_of_one_file:` | column stays documents_data |
| `photo_url(**options)` | `url_of_photo(**options)` |  |
| `photo_changed?` | `has_photo_changed?` |  |
| `photo = nil` | `remove_photo` | new; an empty form field keeps the picture |
| `documents=` | `list_of_documents=` | replaces the whole list |
| `documents` | `list_of_documents` |  |
| `add_document(value)` | `add_document(file)` |  |
| `clear_documents` | `remove_all_documents` |  |
| `documents_changed?` | `have_documents_changed?` |  |
| `documents_data (written to the column)` | `documents_data` | unchanged: rows keep their shape |
| `Gemma::Grant::AttachmentConverter` | `Gemma::Grant::ConvertAttachedFileForDatabaseColumn` | Internal. |
| `Gemma::Grant::AttachmentListConverter` | `Gemma::Grant::ConvertListOfAttachedFilesForDatabaseColumn` | Internal. |
| `Gemma::Grant::AttachmentState(T), SingleAttachment, AttachmentList, SaveEntry(T)` | `Gemma::Grant::TrackedAttachment(T), TrackedAttachedFile, TrackedListOfAttachedFiles, RecordedSave(T)` | Internal. all four, methods in part 9 |

## 3. Rules (validation)

| Before | After | Notes |
| --- | --- | --- |
| `Gemma::Grant::AttachmentValidators` | `Gemma::Grant::AttachedFileValidationRules` |  |
| `validates_attachment_presence_of :photo` | `validates_attached_file_presence_of :photo` |  |
| `validates_attachment_size_of :photo, maximum:, minimum:` | `validates_attached_file_size_of :photo, maximum_size_in_bytes:, minimum_size_in_bytes:` |  |
| `validates_attachment_type_of :photo, accept:, reject:` | `validates_attached_file_type_of :photo, list_of_accepted_mime_types:, list_of_rejected_mime_types:` |  |
| `validates_attachment_dimensions_of :photo, width:, height:` | `validates_attached_file_dimensions_of :photo, width_in_pixels:, height_in_pixels:` |  |
| `validates_attachment_count_of :documents, maximum:, minimum:` | `validates_attached_file_count_of :documents, maximum_number_of_files:, minimum_number_of_files:` |  |
| `validate_file_size_of` | `validates_attached_file_size_of` | Use the arguments above. |
| `validate_content_type_of` | `validates_attached_file_type_of` | Use the arguments above. |
| `validate_presence_of` | `validates_attached_file_presence_of` | Use the arguments above. |
| `validate_dimensions_of` | `validates_attached_file_dimensions_of` | Use the arguments above. |
| `validate_collection_size_of` | `validates_attached_file_count_of` | Use the arguments above. |
| `AttachmentValidators.files, .patterns, .type_matches?` | `list_of_files_held_by, list_of_mime_type_patterns_from, does_mime_type_match_pattern?` | Internal. |

## 4. Uploader

| Before | After | Notes |
| --- | --- | --- |
| `Uploader.upload(io, storage)` | `Uploader.upload_to_storage_named(storage_name, file_contents)` |  |
| `Uploader.new(storage_key)` | `Uploader.new(storage_name)` |  |
| `#upload(io, location:, filename:, declared_content_type:, metadata:, max_size:)` | `#upload_file(file_contents, storage_location:, original_filename:, content_type_declared_by_client:, custom_metadata:, maximum_file_size_in_bytes:)` | three overloads: IO, stored file, form part |
| `#storage` | `#storage_written_to` |  |
| `#storage_key` | `#storage_name` |  |
| `#max_size` | `#maximum_file_size_in_bytes` |  |
| `#generate_location(metadata)` | `#generate_storage_location_for(metadata)` |  |
| `#generate_uid` | `#generate_random_file_name` |  |
| `#custom_metadata(io, metadata)` | `#read_custom_metadata_from(first_bytes_of_file, metadata)` |  |
| `#extract_metadata(prefix, metadata)` | `#read_metadata_from(first_bytes_of_file, metadata)` |  |
| `#extract_stored_metadata(id, filename:)` | `#read_metadata_of_file_stored_at(storage_location, original_filename:)` |  |
| `#detect_mime_type(prefix, metadata)` | `#detect_mime_type_from(first_bytes_of_file, metadata)` |  |
| `load_plugin, finalize_plugins!` | `include Gemma::UploaderFeatures::RecordImageDimensions` | 0.7's messages; the upgrade guide covers them |

## 5. Stored file

| Before | After | Notes |
| --- | --- | --- |
| `Gemma::UploadedFile` | `Gemma::StoredFile` | it can be in either storage; "uploaded" says only how it came |
| `#id` | `#storage_location` | JSON key stays "id" |
| `#storage_key` | `#storage_name` | JSON key stays "storage_key" |
| `#size` | `#size_in_bytes` |  |
| `#content_type` | `#mime_type` | second name for mime_type |
| `#width` | `#width_in_pixels` |  |
| `#height` | `#height_in_pixels` |  |
| `#dimensions` | `#dimensions_in_pixels` |  |
| `#extension` | `#filename_extension` |  |
| `#open` | `#open_for_reading` | with and without a block |
| `#download` | `#download_to_temporary_file` | with and without a block |
| `#stream(destination)` | `#copy_contents_to(io)` |  |
| `#replace(io)` | `#replace_contents_with(io)` |  |
| `#exists?` | `#exists_in_storage?` |  |
| `#delete` | `#delete_from_storage` |  |
| `#storage` | `#storage_holding_this_file` |  |
| `#uploader` | `Gemma::Uploader.new(file.storage_name)` | private: used only by replace_contents_with |
| `Gemma::Metadata` | `Gemma::FileMetadata` |  |
| `Metadata#filename` | `FileMetadata#original_filename` | JSON key stays "filename" |
| `Metadata#size, #width, #height, #dimensions` | `#size_in_bytes, #width_in_pixels, #height_in_pixels, #dimensions_in_pixels` | JSON keys stay |
| `Metadata#extra` | `#custom_metadata` |  |
| `Metadata::BUILT_IN_KEYS` | `LIST_OF_KEYS_READ_FROM_THE_FILE` |  |

## 6. Module

| Before | After | Notes |
| --- | --- | --- |
| `Gemma.cache(io)` | `Gemma.upload_to_temporary_storage(file_contents)` |  |
| `Gemma.store(io)` | `Gemma.upload_to_permanent_storage(file_contents)` |  |
| `Gemma.upload(io, storage)` | `Gemma.upload_to_storage_named(storage_name, file_contents)` |  |
| `Gemma.uploaded_file(json)` | `Gemma.load_stored_file_from_trusted_json(json)` |  |
| `Gemma.with_file(io) { }` | `Gemma.with_temporary_copy_of(file_contents) { }` |  |
| `Gemma.warn, .client_filename, .declared_content_type, .media_type, .read_prefix` | `log_warning, original_filename_given_by_client, content_type_declared_by_client, media_type_without_parameters, read_first_bytes_of` | Internal. |

## 7. Attacher (apps without Grant)

| Before | After | Notes |
| --- | --- | --- |
| `Gemma::Attacher, Uploader::Attacher` | `Gemma::FileAttachment, Uploader::FileAttachment` | one attachment and its state; "attacher" is no everyday word |
| `.new(file, cache_key:, store_key:)` | `.new(attached_file, temporary_storage_name:, permanent_storage_name:)` |  |
| `.from_column(json) / #load_column(json)` | `.load_from_database_column(json)` | one way in |
| `.from_data / #load_data / #set` | `FileAttachment.new(attached_file)` | private |
| `#assign / #attach_cached` | `#attach_new_upload(file_contents), #attach_temporary_file_from_reference(reference)` | the untrusted way in keeps a name of its own |
| `#attach(io, storage)` | `#attach_new_upload then #move_attached_file_to_permanent_storage` | attach_new_upload, then store_permanently |
| `#file, #get, #data` | `#attached_file` | three names for one value |
| `#file!` | `#attached_file!` |  |
| `#file=, #change` | `#replace_attached_file_with(stored_file)` |  |
| `#attached?` | `#has_an_attached_file?` |  |
| `#changed?` | `#has_attached_file_changed?` |  |
| `#cached?` | `#is_file_in_temporary_storage?` |  |
| `#stored?` | `#is_file_in_permanent_storage?` |  |
| `#promote_and_cleanup` | `#store_permanently_and_delete_replaced_file` |  |
| `#promote, #promote_cached` | `#move_attached_file_to_permanent_storage` |  |
| `#destroy_previous` | `#store_permanently_and_delete_replaced_file` | private: part of the line above |
| `#destroy, #destroy_attached` | `#delete_attached_file_from_storage` |  |
| `#column_data` | `#json_for_database_column` |  |
| `#url` | `#url_of_attached_file` |  |
| `#upload, #context, #uploader_class, #cache_key, #store_key` | `Gemma.upload_to_storage_named` | private or unused |
| `ClassMethods, InstanceMethods` | `Gemma::FileAttachment` | folded into the class |
| `Gemma::CachedFileReference` | `Gemma::TemporaryFileReference` | what a form sends back |
| `#id, #storage_key, #metadata` | `#storage_location, #storage_name, #metadata` | JSON keys stay |
| `.parse(json)` | `.parse_untrusted_json(json)` |  |
| `.valid_id?(id)` | `.is_valid_storage_location?(storage_location)` |  |
| `CachedFileReference::ClientMetadata` | `TemporaryFileReference::MetadataGivenByClient` | #filename becomes #original_filename |

## 8. Storages

| Before | After | Notes |
| --- | --- | --- |
| `#upload(io, id, metadata)` | `#write_file(file_contents, storage_location, metadata)` |  |
| `#open(id)` | `#open_file_for_reading(storage_location)` |  |
| `#url(id, **options)` | `#url_of_file_at(storage_location, **options)` |  |
| `#exists?(id)` | `#does_file_exist_at?(storage_location)` |  |
| `#delete(id)` | `#delete_file_at(storage_location)` |  |
| `FileSystem.new(directory, prefix:, clean:, permissions:, directory_permissions:)` | `FileSystem.new(directory, subdirectory:, delete_empty_directories:, file_permissions:, directory_permissions:)` | getters follow the arguments |
| `FileSystem#path(id)` | `#absolute_path_of_file_at(storage_location)` |  |
| `FileSystem#expanded_directory` | `#absolute_storage_directory` |  |
| `DEFAULT_PERMISSIONS` | `DEFAULT_FILE_PERMISSIONS` |  |
| `Memory#store` | `#contents_by_storage_location` | Internal. |
| `Memory#clear!` | `#delete_all_files` |  |
| `Memory#delete_prefixed(prefix)` | `#delete_files_with_location_starting_with(beginning_of_location)` |  |
| `S3.new(bucket, client, prefix:, upload_options:, public:)` | `S3.new(bucket_name, client, key_prefix:, headers_sent_with_each_upload:, are_files_public:)` |  |
| `S3#object_key(id)` | `#object_key_for(storage_location)` |  |
| `S3::Client.new(region, aws_access_key, aws_secret_key, endpoint:, addressing_style:)` | `S3::Client.new(region_name, access_key_id, secret_access_key, endpoint_url:, addressing_style:)` | Amazon's own words for the two keys |
| `S3::Client#sign_request` | `#build_signed_request` | Internal. |
| `S3::AddressingStyle (VirtualHosted, Path)` | `S3::AddressingStyle (BucketInHostName, BucketInPath)` |  |
| `S3::ResponseError` | `S3::UnexpectedResponseError` | #http_method, #status_code, #response_body stay; #resource becomes #requested_resource |
| `S3::SignatureV4 and Signature` | `S3::SignatureVersion4 and Signature` | Internal., Amazon's terms inside stay |

## 9. Type and dimension readers

| Before | After | Notes |
| --- | --- | --- |
| `Gemma::Plugins` | `Gemma::UploaderFeatures` | a module you include in an uploader |
| `Plugins::DetermineMimeType` | `UploaderFeatures::DetectMimeTypeWithChosenTool` |  |
| `.mime_type_tool` | `.tool_used_to_detect_mime_type` |  |
| `DetermineMimeType::Tools (MagicBytes, File, Mime, ContentType)` | `MimeTypeTool (FirstBytesOfFile, FileCommand, FilenameExtension, ContentTypeDeclaredByClient)` |  |
| `.determine_mime_type(io)` | `.detect_mime_type_of(file_contents)` |  |
| `Plugins::StoreDimensions` | `UploaderFeatures::RecordImageDimensions` |  |
| `.dimensions_tool` | `.tool_used_to_read_dimensions` |  |
| `StoreDimensions::Tools (Header, Identify)` | `DimensionsTool (ImageHeader, IdentifyCommand)` |  |
| `.extract_dimensions(io)` | `.read_dimensions_in_pixels_of(file_contents)` |  |
| `MimeTypeAnalyzer, DimensionsAnalyzer, IdentifyAnalyzer, .mime_type_analyzer, .dimensions_analyzer` | `DetectMimeType, ReadImageDimensions, ReadImageDimensionsWithIdentifyCommand` | Internal., each with #perform |
| `Plugins::AddMetadata, Plugins::Column` | `#read_custom_metadata_from, .load_from_database_column` | 0.7's messages |
| `Analyzers::MagicBytes` | `FileTypeDetection::DetectMimeTypeFromFirstBytes` | Internal. |
| `Analyzers::ImageDimensions` | `FileTypeDetection::ReadDimensionsFromImageHeader` | Internal. |
| `Analyzers::ACTIVE_CONTENT_TYPES` | `FileTypeDetection::LIST_OF_MIME_TYPES_A_BROWSER_WOULD_RUN` | becomes a list of safe types in the repair |
| `Gemma::ContentDisposition.inline, .attachment, .build` | `.header_to_show_in_browser, .header_to_download, .build_header` |  |
| `Gemma::Filename.sanitize` | `Gemma::Filename.remove_unsafe_characters_from` | Internal. |
| `ReplayIO, SizeLimitedIO` | `ReplayFirstBytesThenRestIO, SizeLimitedIO` | Internal. |
| `prepare_save, commit_save, undo, commit_destroy` | `move_files_before_save, delete_replaced_files_after_commit, restore_state_after_rollback, delete_all_files_after_record_is_deleted` | Internal. |

## 10. Errors

| Before | After | Notes |
| --- | --- | --- |
| `FileNotFound` | `FileNotFoundInStorageError` |  |
| `FileTooLarge` | `FileExceedsMaximumSizeError` |  |
| `InvalidFile` | `InvalidFileContentsError` |  |
| `InvalidLocation` | `InvalidStorageLocationError` |  |
| `NotCached` | `FileNotInTemporaryStorageError` |  |
| `NoFileAttached` | `NoFileAttachedError` |  |
| `StorageNotRegistered` | `StorageNotConfiguredError` |  |
| `AnalyzerMissing` | `FileAnalysisCommandNotInstalledError` |  |
| `AnalyzerFailed` | `FileAnalysisFailedError` |  |
