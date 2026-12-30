# Gemma attachments with Grant 0.32.6

Start with the [installation, SQLite connection and schema](GRANT_INTEGRATION.md).
A generated Amber app already has a database connection. Use its
`connection primary` on each model. Grant's own SQLite engine loads with
`require "grant/adapter/sqlite/grant_engine"` and accepts a file URL such
as `sqlite3:./db/development.db` or `sqlite3::memory:` for a temporary database.

## Run the examples

From the Gemma checkout, run these commands with Crystal Alpha 1.22.3.

```sh
minecart install --frozen --skip-postinstall --skip-ai-docs --skip-ai-assistant
crystal-alpha run examples/grant_usage.cr
crystal-alpha run examples/grant_with_validations.cr
```

Both programs check their results and exit silently on success.
[Grant usage](examples/grant_usage.cr) saves a custom avatar and a document,
reloads the row, checks the bytes and removes both files.
[Grant validations](examples/grant_with_validations.cr) rejects a missing
avatar and a text upload, accepts a PNG, and tests a two-document limit
before and after the third document is removed.

## Choose an attachment

Include `Gemma::Grant::ModelWithAttachedFiles` in a `Grant::Base` subclass. Each
declaration needs one nullable TEXT column in the database. Grant gets
the typed column definition from the attachment macro.

| Declaration | Database column | Read | Change |
| --- | --- | --- | --- |
| `has_one_attached_file :avatar` | `avatar_data` | `user.avatar` returns a `Gemma::StoredFile?` | Assign an IO or multipart part. Assign `nil` to remove. |
| `has_many_attached_files :documents` | `documents_data` | `user.list_of_documents` returns an array, empty by default | Assign an array to replace the list, or use `add_document`, `remove_document` and `remove_all_documents`. |

For irregular plurals, `has_many_attached_files :photos, name_of_one_file: picture`
generates `add_picture` and `remove_picture`. Pass the uploaded file from
the list to the removal method. Use `has_avatar_changed?` and
`have_documents_changed?` to inspect unsaved assignments.

Use `user.url_of_avatar` for a nullable URL or call `url` on a file. A storage
determines its URL format and options. See [S3 storage](README.md#s3-storage)
for private links and expiration. To read the original bytes, use
`file.open_for_reading(&.gets_to_end)` for small files or consume the IO in chunks.

## Choose a location and size limit

A custom uploader can keep avatars together and bound each upload as
Gemma reads it. Pass the class with
`has_one_attached_file :avatar, uploaded_with: AvatarUploader` in place of the basic
declaration.

```crystal
class AvatarUploader < Gemma::Uploader
  def maximum_file_size_in_bytes : UInt64?
    5_000_000_u64
  end

  def generate_storage_location_for(metadata : Gemma::FileMetadata) : String
    File.join("avatars", super)
  end
end
```

An oversized stream raises `Gemma::FileExceedsMaximumSizeError` during assignment.
A model validation runs later and adds an error to the model.

## Validate before saving

Include `Gemma::Grant::AttachedFileValidationRules` alongside
`Gemma::Grant::ModelWithAttachedFiles`. Choose the rules that apply to the model.

```crystal
validates_attached_file_presence_of :avatar
validates_attached_file_size_of :avatar, maximum_size_in_bytes: 5_000_000_u64
validates_attached_file_type_of :avatar, list_of_accepted_mime_types: ["image/png", "image/jpeg"]
validates_attached_file_dimensions_of :avatar, width_in_pixels: 100..2000, height_in_pixels: 100..2000
validates_attached_file_count_of :documents, maximum_number_of_files: 10
```

For the dimensions rule, include `Gemma::UploaderFeatures::RecordImageDimensions` in
the avatar uploader. A missing measurement fails the rule that needs it.
Presence makes the file required. Size, type and dimensions apply to
each member of a list. Count applies to the list itself. Grant's
`on:`, `if:`, `unless:` and `strict:` options are available on these rules.

## Accept an Amber form

Use a multipart form with an `avatar` file field and the app's `_csrf`
field. Pass the multipart part directly to the setter to retain its
original filename and declared content type. Pass each new document to
`user.add_document` to append to an existing list.

If validation fails, render the form with the model's errors. For an upload
that is still cached, return its serialized reference in a hidden field.
On the next submission, parse that field with
`Gemma::TemporaryFileReference.parse_untrusted_json` and assign the result to the attachment.
Gemma checks the cache key, location and file, then measures the stored
bytes again. A cached id grants access to the file. Keep it within the
authorized form and set a retention period for abandoned cache entries.

## Know when the files change

| Event | Effect |
| --- | --- |
| Assign a new upload | Gemma caches the bytes. The previously committed file remains available. |
| Validation fails | The stored file and database row stay intact. The cached file is available for a retry. |
| Save | Gemma promotes cached uploads inside the save transaction. Grant writes the attachment columns with the row. |
| Commit | At the outer commit Gemma deletes its own temporary copies and superseded files, including intermediate versions saved within the transaction. |
| Roll back | Gemma removes files promoted by the rolled-back saves. The previous row and its files survive. A rolled-back savepoint leaves earlier saves intact. |
| Commit fails or its answer is lost | The database may have stored the row, so Gemma keeps the new file and the previous one, and logs the new file's storage and location. The draft is available for a retry. |
| Destroy and commit | Gemma deletes the row's stored attachments. |

Use attachment setters for imports as well as forms. For example, to
migrate existing files, open each original as an IO, assign it, save the
record, reload by id and compare the bytes before retiring the old copy.
Direct changes to `avatar_data` or `documents_data` bypass cache checks
and Gemma refuses them on save.

## Editing a saved attachment

A blank string or a nameless, zero-byte field keeps the file. A nameless part with bytes uploads normally. Use
`user.remove_avatar` to clear it. A new upload replaces an earlier draft
immediately. A temporary reference from a form stays available until cleanup.

If two people edit the same avatar or list, the second stale `save` returns
`false` before promotion. Read the message “was changed by someone else; reload and try again”
on the field in `user.errors`. The earlier save and the pending upload survive.
Let the user choose what to keep. Calling `reload` discards pending changes.
A rollback or halted save keeps the draft so you can retry. After a reload takes another writer’s version, rollback restores the original attachment and releases the displaced draft.

Use `dup` for a separate row. Gemma copies the bytes into temporary storage
and promotes them to separate permanent locations on save. Use `clone` for
an independent draft with the same row ID. Both operations can read or write
storage. A duplicate does not need the original row to survive until its first save.

At app start and daily, run `Gemma.delete_temporary_files_older_than(2.days)` for
Memory or FileSystem. Choose a window longer than the longest edit session.
The returned count includes only files strictly older than the window.
Symbolic links stay untouched. Other adapters raise an error naming the
storage unless they implement cleanup. Use a lifecycle rule for S3.

S3 shows only recognized PNG, JPEG, GIF and WebP inline. Other content,
including PDF and SVG, downloads as `application/octet-stream`.

Use instance `destroy` or `delete` for attachment cleanup. Class-level
`Model.delete(id)`, `delete_all`, `clear` and direct writes with `update_column`
bypass cleanup. Plan separate file removal when using these operations.

Both attachment macros accept `temporary_storage_name:` and
`permanent_storage_name:` for adapters registered in Gemma settings.

## Diagnose a failed save

- If Grant cannot find a column, compare the table migration with the
  attachment name and its `_data` suffix. Check that the model declares
  the attachment once.
- If registration raises `Grant::DuplicateConnectionError`, keep the
  existing adapter in the app's database configuration.
- If an image fails validation, inspect the detected MIME type and
  dimensions on the cached file. Check the configured uploader and plugins.
- If a removed file still exists, check the result of `save` and whether
  the outer transaction committed. A failed storage deletion after commit
  needs separate cleanup. Reload the row before deciding which file is stale.

The [lifecycle specs](spec/integration/grant_lifecycle_spec.cr) exercise
retries, nested transactions, cached references and deletion failures.
Run them with `crystal-alpha spec spec/integration/grant_lifecycle_spec.cr`.
