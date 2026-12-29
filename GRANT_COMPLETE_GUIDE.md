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

Include `Gemma::Grant::Attachable` in a `Grant::Base` subclass. Each
declaration needs one nullable TEXT column in the database. Grant gets
the typed column definition from the attachment macro.

| Declaration | Database column | Read | Change |
| --- | --- | --- | --- |
| `has_one_attached :avatar` | `avatar_data` | `user.avatar` returns a `Gemma::UploadedFile?` | Assign an IO or multipart part. Assign `nil` to remove. |
| `has_many_attached :documents` | `documents_data` | `user.documents` returns an array, empty by default | Assign an array to replace the list, or use `add_document`, `remove_document` and `clear_documents`. |

For irregular plurals, `has_many_attached :photos, singular: picture`
generates `add_picture` and `remove_picture`. Pass the uploaded file from
the list to the removal method. Use `avatar_changed?` and
`documents_changed?` to inspect unsaved assignments.

Use `user.avatar_url` for a nullable URL or call `url` on a file. A storage
determines its URL format and options. See [S3 storage](README.md#s3-storage)
for private links and expiration. To read the original bytes, use
`file.open(&.gets_to_end)` for small files or consume the IO in chunks.

## Choose a location and size limit

A custom uploader can keep avatars together and bound each upload as
Gemma reads it. Pass the class with
`has_one_attached :avatar, uploader: AvatarUploader` in place of the basic
declaration.

```crystal
class AvatarUploader < Gemma::Uploader
  def max_size : Int64?
    5_000_000_i64
  end

  def generate_location(metadata : Gemma::Metadata) : String
    File.join("avatars", super)
  end
end
```

An oversized stream raises `Gemma::FileTooLarge` during assignment.
A model validation runs later and adds an error to the model.

## Validate before saving

Include `Gemma::Grant::AttachmentValidators` alongside
`Gemma::Grant::Attachable`. Choose the rules that apply to the model.

```crystal
validates_attachment_presence_of :avatar
validates_attachment_size_of :avatar, maximum: 5_000_000
validates_attachment_type_of :avatar, accept: ["image/png", "image/jpeg"]
validates_attachment_dimensions_of :avatar, width: 100..2000, height: 100..2000
validates_attachment_count_of :documents, maximum: 10
```

For the dimensions rule, include `Gemma::Plugins::StoreDimensions` in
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
`Gemma::CachedFileReference.parse` and assign the result to the attachment.
Gemma checks the cache key, location and file, then measures the stored
bytes again. A cached id grants access to the file. Keep it within the
authorized form and set a retention period for abandoned cache entries.

## Know when the files change

| Event | Effect |
| --- | --- |
| Assign a new upload | Gemma caches the bytes. The previously committed file remains available. |
| Validation fails | The stored file and database row stay intact. The cached file is available for a retry. |
| Save | Gemma promotes cached uploads in `before_save`. Grant writes the attachment columns with the row. |
| Commit | Gemma deletes cached copies and superseded files, including intermediate versions saved within the transaction. |
| Roll back | Gemma removes files promoted by the rolled-back saves. The previous row and its files survive. A rolled-back savepoint leaves earlier saves intact. |
| Destroy and commit | Gemma deletes the row's stored attachments. |

Use attachment setters for imports as well as forms. For example, to
migrate existing files, open each original as an IO, assign it, save the
record, reload by id and compare the bytes before retiring the old copy.
Direct changes to `avatar_data` or `documents_data` bypass cache checks
and Gemma refuses them on save.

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
