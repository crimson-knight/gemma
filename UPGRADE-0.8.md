# Upgrading Gemma to 0.8.0

Gemma forwards renamed calls with deprecation warnings throughout 0.8 and later 0.x versions. Version 1.0.0 removes the compatibility names. Section 11 covers unchanged names, internal operations and additional replacements. Update the calls below before upgrading to 1.0. Crystal 1.22.3 accepts the old enum members silently, including symbol arguments. These are `VirtualHosted`, `Path`, `MagicBytes`, `File`, `Mime`, `ContentType`, `Header` and `Identify`. Use the new values in the table.

Search for `Attachable` and `AttachmentValidators` even after a warning-free build. Crystal 1.22.3 can name the new modules in macro warnings while accepting the old `include` lines silently. Replace both includes using sections 2 and 3.

## Configure storage

Assign the two common adapters directly. Register a third adapter with `register_additional_storage_named`. The names `temporary`, `permanent`, `cache` and `store` belong to the two built-in roles. Registering any of them raises `ArgumentError`. Keep the directories, bucket names and prefixes you already use so existing files remain reachable.

On disk, keep `subdirectory: "cache"` for temporary storage and `subdirectory: "store"` for permanent storage if those were your 0.7 folders. Resolve a returned `/store/photo.jpg` under the configured directory. With `"uploads"` as the directory, the file is at `uploads/store/photo.jpg`.

## Read existing columns

New files use `temporary` and `permanent` in the existing `storage_key` field. Gemma reads the earlier `cache` and `store` values in JSON and YAML, including lists. An unrelated save preserves the original text. Keep your TEXT columns and their names.

## Choose one operation

**Grant forms.** If validation fails after an upload, keep `picture.to_json` in a hidden field on that form. Where 0.7 used `Gemma::CachedFileReference.from_json(value)`, restore the picture on retry with `record.picture = Gemma::TemporaryFileReference.parse_untrusted_json(value)`. Call `record.save` and check its return value. Grant promotes the file on a successful save. Keep the hidden value private to the submitting form.

**Without Grant.** For a client reference, call `attach_temporary_file_from_reference`. For new contents, call `attach_new_upload`. To keep the upload, call `store_permanently_and_delete_replaced_file`.

## Changes in application behavior

- Check the return value of `save`. If someone changed the same attachment,
  `save` returns `false` and the field error says “was changed by someone else; reload and try again”.
  Calling `reload` discards the draft. Rollbacks retain edits for retry. After a reload takes another writer’s version, rollback restores the original attachment and releases the displaced draft.
  Replaced files survive until the outermost commit.
- `dup` makes temporary copies for a new record. Saving promotes them to
  independent locations. `clone` keeps the row ID and copies the draft.
  Allow for storage I/O during either operation.
- A blank string or a nameless, zero-byte field keeps the file. A nameless part with bytes uploads normally. Use `remove_photo`
  to clear it. An uploader's size limit also applies to form references.
  Supply app fields in `attachment.upload_context`. Explicit custom fields win.
- A successful Grant retry with a form reference can leave the temporary copy
  in 0.8. The same retry on disk in 0.7.0 removed it. After configuring
  FileSystem or Memory storage at startup, call `Gemma.delete_temporary_files_older_than(2.days)`
  and run it daily. Allow enough time for open forms and retries. For S3, configure bucket expiration.
- S3 now shows only recognized PNG, JPEG, GIF and WebP inline. All other
  types download as `application/octet-stream`. Existing objects keep their
  old headers until rewritten. Private URLs accept 1 through 604,800 seconds.
  Public storage returns an unsigned URL. S3 reads default to a 5 GiB cap.
  Set `maximum_download_size_in_bytes:` on the storage to change it.
- Use the returned location. Gemma adds a random part to custom generated
  names before the extension. Explicit locations and replacements overwrite.
  Byte sizes and cleanup counts use `UInt64`. Pixel counts use `UInt32`.
  Negative upload limits raise `ArgumentError` before the first read.

## Before and after

### Settings

```crystal
# Before
Gemma.configure do |config|
  config.storages["cache"] = temporary
  config.storages["store"] = permanent
  config.storages["archive"] = archive
end

# After
Gemma.configure do |config|
  config.temporary_storage = temporary
  config.permanent_storage = permanent
  config.register_additional_storage_named("archive", archive)
end
```

### A storage

```crystal
# Before
disk = Gemma::Storage::FileSystem.new("uploads", prefix: "store", clean: true)
disk.upload(io, "photo.jpg")
disk.url("photo.jpg")

# After
disk = Gemma::Storage::FileSystem.new("uploads", subdirectory: "store", delete_empty_directories: true)
disk.write_file(io, "photo.jpg")
disk.url_of_file_at("photo.jpg") # => "/store/photo.jpg"
```

### A picture

Replace a local `remove_picture` wrapper with the method generated by `has_one_attached_file :picture`. Assigning `nil` still clears the field. Save the record to commit the removal.

```crystal
# Before, in your Grant model
include Gemma::Grant::Attachable
has_one_attached :photo, uploader: PictureUploader
# record.photo_url
# record.photo = nil

# After, in your Grant model
include Gemma::Grant::ModelWithAttachedFiles
has_one_attached_file :photo, uploaded_with: PictureUploader
# record.url_of_photo
# record.remove_photo
```

### A list

Keep the original declaration symbol. Both `:documents` and `:list_of_documents` give you `list_of_documents` and `list_of_documents=`. They use different TEXT columns, `documents_data` and `list_of_documents_data`, respectively. The unprefixed declaration also accepts `documents` and `documents=` with deprecation warnings.

Gemma keeps a name that starts with `list_of_`, `collection_of_` or `array_of_` followed by at least one character. For example, `:list_of_x` keeps its name and `:listing` gains `list_of_`. Helpers use the words after the prefix. For `:list_of_documents`, use `add_document(file)`, `remove_document(file)`, `remove_all_documents` and `have_documents_changed?`. Each `file.url` still works. Use `name_of_one_file:` to override the singular.

```crystal
# Before
has_many_attached :documents, singular: document
# record.documents = [io]
# record.clear_documents

# After
has_many_attached_files :documents, name_of_one_file: document
# record.list_of_documents = [io]
# record.remove_all_documents
```

### Rules

Warnings list optional arguments together. For the default uploader and a PNG-only rule, you need just `has_one_attached_file :picture` and `validates_attached_file_type_of :picture, list_of_accepted_mime_types: ["image/png"]`.

```crystal
# Before
include Gemma::Grant::AttachmentValidators
validates_attachment_size_of :photo, maximum: 5_000_000
validates_attachment_count_of :documents, maximum: 3

# After
include Gemma::Grant::AttachedFileValidationRules
validates_attached_file_size_of :photo, maximum_size_in_bytes: 5_000_000_u64
validates_attached_file_count_of :documents, maximum_number_of_files: 3
```

A custom storage can keep its five methods while you update the signatures together. A custom uploader can still override the previous location and metadata hooks, including calls to `super`. Rename the override when you migrate the uploader. Keep Grant's `message:`, `on:`, `if:`, `unless:` and `strict:` options as they are.

## Public names

The table uses `:photo` and `:documents`. For a prefixed declaration, follow “A list” above. Method names following a hash belong to instances. The settings object is yielded by `Gemma.configure`.

## 1. Settings and storages

| Before | After | Notes |
| --- | --- | --- |
| `config.storages["cache"] =` | `config.temporary_storage =` | holds an upload until its record is saved |
| `config.storages["store"] =` | `config.permanent_storage =` | holds the files of saved records |
| `config.storages["archive"] = storage` | `config.register_additional_storage_named("archive", storage)` | Register an additional storage. |
| `Gemma.find_storage(name)` | `Gemma.find_storage_named(storage_name)` |  |
| `SETTINGS` | `SHARED_SETTINGS` | Internal. |
| `SNIFF_BYTES` | `NUMBER_OF_BYTES_READ_TO_DETECT_THE_FILE_TYPE` |  |

## 2. Model (Grant)

| Before | After | Notes |
| --- | --- | --- |
| `Gemma::Grant::Attachable` | `Gemma::Grant::ModelWithAttachedFiles` |  |
| `has_one_attached :photo, uploader:` | `has_one_attached_file :photo, uploaded_with:, temporary_storage_name:, permanent_storage_name:` | column stays photo_data |
| `has_many_attached :documents, uploader:, singular:` | `has_many_attached_files :documents, uploaded_with:, name_of_one_file:, temporary_storage_name:, permanent_storage_name:` | column stays documents_data |
| `photo_url(**options)` | `url_of_photo(**options)` |  |
| `photo_changed?` | `has_photo_changed?` |  |
| `photo = nil` | `remove_photo` | Migration note: nil assignment still works. Call the removal method for an explicit removal. |
| `documents=` | `list_of_documents=` | For `:list_of_documents`, keep the existing setter. |
| `documents` | `list_of_documents` | For `:list_of_documents`, keep the existing reader. |
| `add_document(value)` | `add_document(file)` | For `:list_of_documents`, replace the old default `add_list_of_document` with `add_document` and `remove_list_of_document` with `remove_document`. |
| `clear_documents` | `remove_all_documents` | Also replaces `clear_list_of_documents`. |
| `documents_changed?` | `have_documents_changed?` | Also replaces `list_of_documents_changed?`. |
| `documents_data (written to the column)` | `documents_data` | Migration note: Grant keeps the generated TEXT column name. |
| `Gemma::Grant::AttachmentConverter` | `Gemma::Grant::ConvertAttachedFileForDatabaseColumn` | Internal. |
| `Gemma::Grant::AttachmentListConverter` | `Gemma::Grant::ConvertListOfAttachedFilesForDatabaseColumn` | Internal. |
| `Gemma::Grant::AttachmentState(T), SingleAttachment, AttachmentList, SaveEntry(T)` | `Gemma::Grant::TrackedAttachment(T), TrackedAttachedFile, TrackedListOfAttachedFiles, RecordedSave(T)` | Internal. See the save callbacks below. |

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
| `load_plugin, finalize_plugins!` | `include Gemma::UploaderFeatures::RecordImageDimensions` | Migration note: these macros already raised in 0.7. Include the feature you need and remove the finalization call. |

## 5. Stored file

| Before | After | Notes |
| --- | --- | --- |
| `Gemma::UploadedFile` | `Gemma::StoredFile` | The file may be temporary or permanent. |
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
| `#uploader` | `Gemma::Uploader.new(file.storage_name)` | Create an uploader for the same storage. |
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
| `Gemma::Attacher, Uploader::Attacher` | `Gemma::FileAttachment, Uploader::FileAttachment` | Use the nested class for a custom uploader. |
| `.new(file, cache_key:, store_key:)` | `.new(attached_file, temporary_storage_name:, permanent_storage_name:)` |  |
| `.from_column(json) / #load_column(json)` | `.load_from_database_column(json)` | one way in |
| `.from_data / #load_data / #set` | `FileAttachment.new(attached_file)` | Pass the trusted value to the constructor. |
| `#assign / #attach_cached` | `#attach_new_upload(file_contents), #attach_temporary_file_from_reference(reference)` | Use the reference method for untrusted input. |
| `#attach(io, storage)` | `#attach_new_upload then #move_attached_file_to_permanent_storage` | The second call copies the upload to permanent storage. |
| `#file, #get, #data` | `#attached_file` | three names for one value |
| `#file!` | `#attached_file!` |  |
| `#file=, #change` | `#replace_attached_file_with(stored_file)` |  |
| `#attached?` | `#has_an_attached_file?` |  |
| `#changed?` | `#has_attached_file_changed?` |  |
| `#cached?` | `#is_file_in_temporary_storage?` |  |
| `#stored?` | `#is_file_in_permanent_storage?` |  |
| `#promote_and_cleanup` | `#store_permanently_and_delete_replaced_file` |  |
| `#promote, #promote_cached` | `#move_attached_file_to_permanent_storage` |  |
| `#destroy_previous` | `#store_permanently_and_delete_replaced_file` | Removed as a separate step. The combined operation handles cleanup. |
| `#destroy, #destroy_attached` | `#delete_attached_file_from_storage` |  |
| `#column_data` | `#json_for_database_column` |  |
| `#url` | `#url_of_attached_file` |  |
| `#upload` | `Gemma.upload_to_storage_named` | Pass the storage name first. |
| `#context` | `#upload_context` | This instance hash now supplies custom metadata for new uploads. |
| `#uploader_class` | `self.class.uploader_for_attached_files` | Ask the attachment class which uploader it uses. |
| `#cache_key, #store_key` | `temporary_storage_name:, permanent_storage_name:` | Migration note: specify these names when constructing an attachment. |
| `ClassMethods, InstanceMethods` | `Gemma::FileAttachment` | Migration note: these internal mixins assumed private state. Subclass FileAttachment instead. |
| `Gemma::CachedFileReference` | `Gemma::TemporaryFileReference` | what a form sends back |
| `#id, #storage_key` | `#storage_location, #storage_name` | JSON keys stay |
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
| `S3.new(bucket, client, prefix:, upload_options:, public:)` | `S3.new(bucket_name, client, key_prefix:, headers_sent_with_each_upload:, are_files_public:, maximum_download_size_in_bytes:)` |  |
| `S3#object_key(id)` | `#object_key_for(storage_location)` |  |
| `S3::Client.new(region, aws_access_key, aws_secret_key, endpoint:, addressing_style:)` | `S3::Client.new(region_name, access_key_id, secret_access_key, endpoint_url:, addressing_style:)` | The access key and secret keep their positions. |
| `S3::Client#sign_request` | `#build_signed_request` | Internal. |
| `S3::AddressingStyle (VirtualHosted, Path)` | `S3::AddressingStyle (BucketInHostName, BucketInPath)` | Migration note: enum members must be declared with the enum. Both work silently on Crystal 1.22.3. |
| `FileSystem#prefix` | `#subdirectory` | |
| `FileSystem#permissions` | `#file_permissions` | |
| `FileSystem#clean?` | `#delete_empty_directories?` | |
| `S3#bucket` | `#bucket_name` | |
| `S3#public?` | `#are_files_public?` | |
| `S3::Client#region` | `#region_name` | |
| `S3::Client#aws_access_key` | `#access_key_id` | |
| `S3::Client#endpoint` | `#endpoint_url` | |
| `S3::ResponseError#resource` | `#requested_resource` | |
| `S3::ResponseError` | `S3::UnexpectedResponseError` | #http_method, #status_code, #response_body stay; #resource becomes #requested_resource |
| `S3::SignatureV4` | `S3::SignatureVersion4` | Internal. The nested Signature keeps its name. |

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
| `MimeTypeAnalyzer, DimensionsAnalyzer, IdentifyAnalyzer, .mime_type_analyzer, .dimensions_analyzer` | `DetectMimeType, ReadImageDimensions, ReadImageDimensionsWithIdentifyCommand` | Internal. Call #perform on the chosen reader. |
| `Plugins::AddMetadata, Plugins::Column` | `#read_custom_metadata_from, .load_from_database_column` | Migration note: these modules already raised in 0.7. Implement a reader or use the built-in column methods. |
| `Analyzers::MagicBytes` | `FileTypeDetection::DetectMimeTypeFromFirstBytes` | Internal. |
| `Analyzers::ImageDimensions` | `FileTypeDetection::ReadDimensionsFromImageHeader` | Internal. |
| `Analyzers::ACTIVE_CONTENT_TYPES` | `FileTypeDetection::LIST_OF_MIME_TYPES_A_BROWSER_WOULD_RUN` | Internal. |
| `Gemma::ContentDisposition.inline, .attachment, .build` | `.header_to_show_in_browser, .header_to_download, .build_header` |  |
| `Gemma::Filename.sanitize` | `Gemma::Filename.remove_unsafe_characters_from` | Internal. |
| `ReplayIO` | `ReplayFirstBytesThenRestIO` | Internal. |
| `prepare_save, commit_save, undo, commit_destroy` | `move_files_before_save, delete_replaced_files_after_commit, restore_state_after_rollback, delete_all_files_after_record_is_deleted` | Internal. |

The former analyzer classes now receive the bytes at construction. Call `perform` on the reader. Include uploader features directly. Calls to `load_plugin` and `finalize_plugins!` already failed in 0.7 and still give migration instructions.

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

## 11. Other 0.7 declarations

Each row groups names with the same receiver. Read receivers relative to `Gemma`.
A dot introduces a class method, a hash introduces an instance method or macro,
and two colons introduce a nested name. The first row lists top-level names.
Keep the spelling of a member when only its enclosing type changes. Crystal can
warn on the type alias even when the member itself has the same name.

| 0.7 receiver | 0.7 names | What to do and why |
| --- | --- | --- |
| `Top level` | `Gemma Log Settings Error Filename ContentDisposition Grant Uploader SizeLimitedIO Storage Storage::Base Storage::FileSystem Storage::Memory Storage::S3 Storage::S3::Client Storage::S3::AddressingStyle` | These types, namespaces and logger keep their names. |
| `Gemma` | `.settings .configure` | Both entry points still use the shared settings. |
| `Settings` | `#storages=` | Set temporary_storage and permanent_storage, then use register_additional_storage_named for extras. The roles now have dedicated setters. |
| `Uploader` | `#inherited` | Crystal still invokes this hook to bind each subclass to its attachment class. |
| `Uploader::Attacher` | `.uploader_class` | Call Uploader::FileAttachment.uploader_for_attached_files to select the uploader for this subclass. |
| `Attacher` | `.uploader_class` | Call FileAttachment.uploader_for_attached_files to get the class that handles uploads. |
| `InvalidFile` | `.new` | Construct InvalidFileContentsError. The constructor keeps its name. |
| `UploadedFile` | `.new` | Use StoredFile.new with storage_location: and storage_name: for the two identifiers. |
| `UploadedFile` | `#metadata #mime_type #original_filename #url #==` | StoredFile keeps these readers and the equality operator. |
| `CachedFileReference` | `.new #metadata` | Use TemporaryFileReference.new with storage_location: and storage_name:. The metadata reader stays. |
| `CachedFileReference::ClientMetadata` | `.new #filename` | Use MetadataGivenByClient.new with original_filename: and read original_filename to get the client's name. |
| `Metadata` | `.new #filename= #size= #width= #height= #extra=` | FileMetadata.new and the setters use original_filename, size_in_bytes, width_in_pixels, height_in_pixels and custom_metadata. Use UInt64 for bytes and UInt32 for pixels. |
| `Metadata` | `#mime_type #mime_type= #to_json #to_yaml` | FileMetadata keeps these accessors and serializers for stored rows. |
| `Grant::Attachable` | `#photo #photo= #photo_data #photo_data= #documents_data #documents_data= #remove_document` | Generated field and column names and single-file removal from a list stay the same. Assign through the attachment fields. Grant manages the data columns. |
| `Grant::AttachmentConverter` | `#to_db #from_db #from_rs` | Grant calls the same conversion methods on ConvertAttachedFileForDatabaseColumn. |
| `Grant::AttachmentListConverter` | `#to_db #from_db #from_rs` | Grant calls the same conversion methods on ConvertListOfAttachedFilesForDatabaseColumn. |
| `Grant::SaveEntry` | `.new #written #column_before #list_of_promotions` | RecordedSave keeps these internal names. Each promotion now records ownership for rollback. |
| `Grant::SaveEntry` | `#undone? #undone= #promoted_files #cached_files` | Grant owns rollback state. Its internal record uses was_rolled_back?, was_rolled_back=, list_of_promoted_files and list_of_temporary_files. |
| `Grant::AttachmentState` | `.new #committed #expected_column #current_value #snapshot` | TrackedAttachment keeps these names for snapshots of a save. Only concrete subclasses create instances. |
| `Grant::AttachmentState` | `#changed?` | Use has_changed? to test for a pending change before saving. |
| `Grant::SingleAttachment` | `.new #current_value #snapshot` | TrackedAttachedFile retains these internal names. Use file_attachment: for the attachment argument. |
| `Grant::AttachmentList` | `.new #current_value #snapshot` | TrackedListOfAttachedFiles retains these names. Its factory argument is build_file_attachment:. |
| `Grant::AttachmentState, Grant::SingleAttachment, Grant::AttachmentList` | `#cached_attachers #files_of #cached?` | Grant handles these internal operations during a save. They became list_of_temporary_attachments, list_of_files_in and does_file_use_temporary_storage?. |
| `Grant::SingleAttachment` | `#attacher #file #assign` | Use the generated model field for assignments. Grant tracks its ownership through file_attachment, attached_file and attach_form_value. |
| `Grant::AttachmentList` | `#list_of_attachers #files #replace #add #remove #clear` | Use the generated list methods. Grant tracks ownership through list_of_file_attachments, list_of_files, replace_all_files_with, add_file, remove_file and remove_all_files. |
| `Storage::FileSystem` | `#directory #directory_permissions ::DEFAULT_DIRECTORY_PERMISSIONS` | Directory settings and the default directory mode keep their names. |
| `Storage::Memory` | `.new` | The in-memory adapter still has a zero-argument constructor. |
| `Storage::S3` | `#client ::DEFAULT_URL_EXPIRY` | The client reader and default URL lifetime keep their names. |
| `Storage::S3::Client` | `#addressing_style #inspect #put_object #get_object #head_object #delete_object #presigned_url .parse_endpoint .default_addressing_style` | These methods keep their names. Use UInt64 for the streamed byte count and endpoint_url for the parsed address. |
| `Storage::S3::Client` | `::CONNECT_TIMEOUT ::READ_TIMEOUT ::ERROR_BODY_LIMIT_BYTES ::SPACES_HOST_SUFFIX ::HEADER_NAME_TOKEN` | These internal limits and parsing constants keep their names. |
| `Storage::S3::ResponseError` | `.new #http_method #status_code #response_body` | UnexpectedResponseError keeps these names. Use requested_resource: to identify the request target and UInt16 for status_code. |
| `Storage::S3::SignatureV4` | `.new #aws_access_key #region #service #inspect #sign #presign .long_date .uri_encode` | SignatureVersion4 keeps the signer's constructor and methods. |
| `Storage::S3::SignatureV4` | `::ALGORITHM ::EMPTY_PAYLOAD_HASH ::UNSIGNED_PAYLOAD ::LONG_DATE_FORMAT ::SHORT_DATE_FORMAT ::MAXIMUM_PRESIGNED_EXPIRY_SECONDS ::Signature` | The constants and result record stay under SignatureVersion4. |
| `Storage::S3::SignatureV4::Signature` | `.new #aws_access_key #credential_scope #canonical_request #string_to_sign #signed_header_names #hex_signature #authorization_header` | The result record keeps its fields and header method. |
| `Top level` | `Analyzers` | Use FileTypeDetection for the namespace that groups header readers. |
| `Analyzers::ImageDimensions` | `.dimensions ::JPEG_FRAME_MARKERS` | ReadDimensionsFromImageHeader keeps the method and marker table. |
| `Analyzers::MagicBytes` | `.mime_type .extension_for .extension_matches? ::EXTENSIONS ::HEIC_BRANDS ::HEIF_BRANDS ::AVIF_BRANDS ::M4A_BRANDS ::MOV_BRANDS ::MP4_BRANDS` | DetectMimeTypeFromFirstBytes keeps the lookup methods and format tables. |
| `Plugins::AddMetadata, Plugins::Column` | `#included` | These hooks already raised in 0.7. Follow the inclusion diagnostics in section 9. |
| `Plugins::DetermineMimeType, Plugins::StoreDimensions` | `#included ::ClassMethods` | Include the replacement feature. Crystal still invokes its inclusion hook to install the class methods. |
| `Plugins::DetermineMimeType` | `#detect_mime_type` | Override detect_mime_type_from on the uploader. The feature supplies this hook when included. |
| `Plugins::StoreDimensions` | `#extract_metadata` | Override read_metadata_from on the uploader. The feature supplies this hook when included. |
| `Plugins::DetermineMimeType::MimeTypeAnalyzer` | `.new #call` | Use DetectMimeType.new(...).perform. The reader now receives the sample and metadata at construction. |
| `Plugins::StoreDimensions::DimensionsAnalyzer` | `.new #call` | Use ReadImageDimensions.new(...).perform. The reader now receives the sample at construction. |
| `Plugins::StoreDimensions::IdentifyAnalyzer` | `.new #dimensions` | Use ReadImageDimensionsWithIdentifyCommand.new(...).perform to run the configured reader. |
| `ContentDisposition` | `::TRADITIONAL_ESCAPED_CHARACTER ::RFC_5987_ESCAPED_CHARACTER ::Disposition ::Disposition::Inline ::Disposition::Attachment` | The escaping patterns, enum and both values retain their names. |
| `Filename` | `::MAX_BYTES ::BIDI_CONTROLS` | The byte limit and direction controls retain their names. |
| `ReplayIO` | `.new #read #write` | ReplayFirstBytesThenRestIO.new takes first_bytes_of_file: for the prefix. The IO method names stay the same. |
| `SizeLimitedIO` | `.new #bytes_read #read #write` | The IO methods keep their names. Byte counts and limits now use UInt64 because they are nonnegative. |
