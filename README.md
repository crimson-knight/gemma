# Gemma

[Upgrading to 0.8.0](UPGRADE-0.8.md)

[![GitHub release](https://img.shields.io/github/release/crimson-knight/gemma.svg)](https://github.com/crimson-knight/gemma/releases/)
[![GitHub license](https://img.shields.io/github/license/crimson-knight/gemma)](https://github.com/crimson-knight/gemma/blob/master/LICENSE)

Gemma is a toolkit for file attachments in Crystal applications. Heavily inspired by [Shrine for Ruby](https://shrinerb.com).

This is a fork from [JetRockets](https://github.com/jetrockets/shrine.cr)

## Installation

1. Add the dependency to your `shard.yml`:

   ```yaml
   dependencies:
     gemma:
       github: crimson-knight/gemma
       commit: <verified full commit for Gemma 0.8.1>
   ```

2. Run `minecart install`, review and commit `shard.lock`, then use
   `minecart install --frozen` in CI. Gemma has one runtime dependency:
   Beryl, pinned to an exact version. In an app with Amber or Grant, use
   Amber 2.0.0-beta.26.1 and Grant 0.32.6 or later, which pin the same Beryl.

This release requires Crystal 1.22.3 or later in the 1.x series
(`>= 1.22.3, < 2.0.0`). Earlier releases accepted Crystal 1.21.0 and later
(`>= 1.21.0, < 2.0.0`). The test suite uses Crystal Alpha 1.22.3.

## Usage

```crystal
require "gemma"
```

Configure the storages once at boot (in an Amber app,
`config/initializers/gemma.cr`):

```crystal
Gemma.configure do |config|
  config.temporary_storage = Gemma::Storage::FileSystem.new("uploads", subdirectory: "cache")
  config.permanent_storage = Gemma::Storage::FileSystem.new("uploads", subdirectory: "store")
end
```

Here `temporary` and `permanent` are storage roles. A URL of `/store/photo.jpg`
points to `uploads/store/photo.jpg` on disk. Keep `uploads/cache` private.
With `subdirectory: nil`, `url_of_file_at` returns the encoded absolute
filesystem path for server use only. Keep it out of pages and API responses.
For a public address, configure a subdirectory that your server serves.
Gemma refuses symbolic links anywhere below the configured directory,
including links to another file inside it. Expiration skips links.
Give only the app write access so paths stay put during each operation.

Then upload any `IO` (a file, a request body, a socket) to a storage by
name. Gemma streams it once, counts its size and reads its MIME type from
the bytes:

```crystal
stored_file = Gemma.upload_to_storage_named("permanent", file)
stored_file.size_in_bytes      # => 753
stored_file.mime_type # => "image/png"
stored_file.url       # => "/store/0f1e...a9.png"
```

The client's filename and custom fields can be passed; Gemma sanitizes the
filename and ignores attempts to set `size`, `mime_type`, `width` or
`height`, which come from the file (unless an uploader opts in to the
client's claim for unrecognized bytes; see Determine MIME Type):

```crystal
Gemma.upload_to_storage_named("permanent", file, original_filename: "photo.png", custom_metadata: {"album" => "trips"})
```

In an Amber controller, pass the multipart part itself so the client's
filename and `Content-Type` come along:

```crystal
Gemma.upload_to_storage_named("temporary", params.files["avatar"])
```

A stored file is a value. Open it, download it to a tempfile, or store its
JSON (`{"id": ..., "storage_key": ..., "metadata": {...}}`) in a text column:

```crystal
stored_file.open_for_reading(&.gets_to_end)
stored_file.download_to_temporary_file { |tempfile| tempfile.path }

json = stored_file.to_json
same_file = Gemma::StoredFile.from_json(json)
```

### Custom uploaders

Subclass `Gemma::Uploader` and override its methods. This one limits the
size of uploads and stores them under a directory:

```crystal
class AvatarUploader < Gemma::Uploader
  def maximum_file_size_in_bytes : UInt64?
    5_000_000_u64
  end

  def generate_storage_location_for(metadata : Gemma::FileMetadata) : String
    File.join("avatars", super)
  end
end

AvatarUploader.upload_to_storage_named("permanent", file)
```

An upload past `maximum_file_size_in_bytes` raises `Gemma::FileExceedsMaximumSizeError` while it streams, and
nothing is left in storage. `Gemma.upload_to_permanent_storage(io, maximum_file_size_in_bytes: ...)` sets a limit
for one call.

### S3 storage

Gemma 0.8.1 does not support temporary AWS session tokens or a choice of
minimum TLS version. HTTPS uses the system defaults without requiring TLS 1.3.
Choose an HTTPS endpoint for production. An `http://` endpoint sends requests
in cleartext without a separate opt-in.

#### Creating a Client

Gemma talks to S3 itself: it signs requests with AWS Signature Version 4 and
uses `HTTP::Client`, so it needs no XML library. Beryl, a shard written in
Crystal, signs by default.

Choose the supported OpenSSL fallback if your app has to sign with OpenSSL.
It switches the HMAC of the signature. SHA-256 keeps using Beryl.
For an app with entry point `src/my_app.cr`, use this build command.

```sh
crystal-alpha build src/my_app.cr -Duse_openssl
```

Amber reads the same flag, so it also switches Amber's HTTPS listener and SMTP.
Together with `-Dwithout_openssl` the build stops. crystal-alpha then says to
drop `-Duse_openssl`. Stock Crystal stops with the standard library's message,
"The `without_openssl` flag is preventing you to use the LibSSL module", and
does so for `-Dwithout_openssl` alone as well.
With crystal-alpha, the default build of an app that requires only Gemma names
no part of OpenSSL. On stock Crystal, the standard library's `HTTP::Client` and
`IO::Digest` still require it.

```crystal
client = Gemma::Storage::S3::Client.new("us-east-2", "key", "secret")
```

For S3 compatible services, like DigitalOcean Spaces or MinIO, set a custom endpoint_url:

```crystal
client = Gemma::Storage::S3::Client.new("nyc3", "key", "secret", endpoint_url: "https://nyc3.digitaloceanspaces.com")
client = Gemma::Storage::S3::Client.new("us-east-1", "key", "secret", endpoint_url: "http://localhost:9000")
```

The client addresses buckets in one of two styles:

- `:bucket_in_host_name` (`https://<bucket>.<endpoint host>/<key>`), the default for AWS and
  DigitalOcean Spaces. Spaces presigned URLs only work in this style.
- `:bucket_in_path` (`https://<endpoint host>/<bucket>/<key>`), the default for any other endpoint
  such as MinIO. Choose it on AWS for bucket names that contain dots.

```crystal
client = Gemma::Storage::S3::Client.new("us-east-2", "key", "secret", addressing_style: :bucket_in_path)
```

A request that fails raises `Gemma::Storage::S3::UnexpectedResponseError`, whose message holds the
HTTP status and the raw response body (`#status_code`, `#response_body`).
`Gemma::Storage::S3#open_file_for_reading` raises `Gemma::FileNotFoundInStorageError` for a missing object.

#### Create a S3 storage

The storage is initialized by providing your bucket and client:

```crystal
storage = Gemma::Storage::S3.new(bucket_name: "bucket_name", client: client, key_prefix: "prefix")
```

Sometimes you'll want to add additional upload options to all S3 uploads. You can do that by passing `headers_sent_with_each_upload:`:

```crystal
storage = Gemma::Storage::S3.new(bucket_name: "bucket_name", client: client, headers_sent_with_each_upload: { "x-amz-acl"=> "public-read" })
```

You can tell S3 storage to make uploads public:

```crystal
storage = Gemma::Storage::S3.new(bucket_name: "bucket_name", client: client, are_files_public: true)
```

S3 reads stop at 5 GiB by default. Set `maximum_download_size_in_bytes:`
on the S3 storage to change this limit. A larger object raises
`Gemma::FileExceedsMaximumSizeError`.

Public storage returns a plain URL. For private objects, `#url_of_file_at`
returns a presigned GET URL valid for one day. Pass `expires_in:` (a `Time::Span`
or seconds) to change that:

```crystal
storage.url_of_file_at("photo.jpg", expires_in: 1.hour)
```

Gemma checks the bytes before signing the upload. S3 serves recognized PNG,
JPEG, GIF and WebP inline. It sends everything else, including SVG and PDF,
as an attachment with type `application/octet-stream`. Signed links last
from 1 through 604,800 seconds.

### ORM usage example

#### Grant

Add [Grant 0.32.6](GRANT_INTEGRATION.md) to the app's dependencies.
The example uses Grant's own SQLite engine. An Amber app that already
registers `primary` in `config/database.cr` can reuse that connection.
Each macro declares a `<name>_data` column that holds JSON as TEXT.
Add that column to the table and let the macro define it on the model.

<!-- The block below is compiled by spec/probes/json_any_probe_spec.cr. -->
```crystal
require "gemma"
require "grant"
require "grant/adapter/sqlite/grant_engine"
require "gemma/grant"

Grant::Connections << Grant::Adapter::Sqlite.new(name: "primary", url: "sqlite3:./db/development.db")

class User < Grant::Base
  connection primary
  table users

  include Gemma::Grant::ModelWithAttachedFiles
  include Gemma::Grant::AttachedFileValidationRules

  column id : Int64, primary: true
  column first_name : String?

  # Single file attachment; declares `avatar_data`.
  has_one_attached_file :avatar

  # Multiple file attachments; declares `documents_data`.
  has_many_attached_files :documents

  validates_attached_file_size_of :avatar, maximum_size_in_bytes: 5_000_000_u64
  validates_attached_file_type_of :avatar, list_of_accepted_mime_types: ["image/jpeg", "image/png"]
  validates_attached_file_count_of :documents, maximum_number_of_files: 10
end

user = User.new(first_name: "John")
File.open("avatar.jpg") { |file| user.avatar = file }
File.open("doc1.pdf") { |file| user.add_document(file) }
File.open("doc2.pdf") { |file| user.add_document(file) }
user.save! # Promote the cached files and write the columns.

user.url_of_avatar
user.list_of_documents.map(&.url)
```

The migration adds one TEXT column per attachment:

```sql
ALTER TABLE users ADD COLUMN avatar_data TEXT;
ALTER TABLE users ADD COLUMN documents_data TEXT;
```

What happens when:

- **Assigning** (`user.avatar = io`, an Amber multipart part, or a
  `Gemma::TemporaryFileReference` from a re-rendered form) uploads to the cache
  only. A reference is accepted only for a file the cache holds, and its size
  and type are read again from the bytes.
- **Saving** promotes the cached file inside the save transaction and
  writes the column in the same statement.
- **After the outer transaction commits**, Gemma deletes replaced files,
  removed files and temporary copies it owns. If the save is certain to be undone, the
  promoted file is deleted and the stored one is kept. If the commit fails, both files stay.
- **`remove_document(file)`, `remove_all_documents`, `user.remove_avatar`** change
  the record. Saved files remain until the outer commit.
- **Destroying** deletes the stored files after the destroy commits.
- **Setting `avatar_data` directly** is refused at save, because it would
  skip the checks assignment makes.

A cached reference works like a bearer token: whoever holds its id can
attach that cached file. The ids are 128 random bits, so keep them in the
form that uploaded the file and out of logs and URLs. A form can reuse its temporary reference until cleanup.

At app start and daily, call `Gemma.delete_temporary_files_older_than(2.days)` with
an age longer than a form or a retry can stay open. Memory and FileSystem
return the number of older temporary files deleted. Disk cleanup skips
symbolic links. For S3 temporary storage, set a bucket lifecycle rule.

A blank string or a nameless, zero-byte field keeps the file. A nameless part with bytes uploads normally. Call
`user.remove_avatar` to clear it. If another writer changed that attachment
since the row was loaded, `save` returns `false`. The message in
`user.errors[:avatar]` is “was changed by someone else; reload and try again”.
Show the conflict before calling `reload`, which discards pending edits.
A rollback keeps edits available for another save. After a reload takes another writer’s version, rollback restores the original attachment and releases the displaced draft.

Use `dup` for a new record with its own files. It copies bytes to temporary
storage, so it can perform I/O and raise. Use `clone` for another draft of
the same row. Each draft can be edited independently.

Validators (`validates_attached_file_presence_of`, `_size_of`, `_type_of`,
`_dimensions_of`, `_count_of`) are Grant rules and take `on:`, `if:`,
`unless:` and `strict:`. A file whose size, type or dimensions Gemma could
not read fails the rule that needs them.

`has_many_attached_files :list_of_documents` keeps `list_of_documents` and
`list_of_documents=` and stores file references in `list_of_documents_data`.
The same rule applies to `collection_of_` and `array_of_`. Helpers use the
words after the prefix, as in `add_document` and `remove_all_documents`.
`has_many_attached_files :documents, name_of_one_file: document_file` names the helpers
`add_document_file` and `remove_document_file`.

#### Other ORMs

Store the file's JSON in a text column and attach through
`Gemma::FileAttachment`, which caches an upload and promotes it to permanent
storage:

```crystal
attachment = Gemma::FileAttachment.new
attachment.attach_new_upload(file)        # uploads to "temporary"
attachment.move_attached_file_to_permanent_storage # copies to "permanent"
column_value = attachment.json_for_database_column
# Save column_value in the row and commit. Then delete the file it replaced:
attachment.store_permanently_and_delete_replaced_file

attachment = Gemma::FileAttachment.load_from_database_column(column_value)
attachment.attached_file.try(&.url)
```

## Uploader features

UploaderFeatures are modules an uploader includes. Without any, every upload records
its size (counted while it streams) and its MIME type (from Gemma's built-in
magic-byte sniffer, which needs no external command).

### Store Dimensions

Records the width and height of uploaded images. Files that are not images
are stored without dimensions.

```crystal
class ImageUploader < Gemma::Uploader
  include Gemma::UploaderFeatures::RecordImageDimensions
end

image = ImageUploader.upload_to_storage_named("permanent", file)
image.width_in_pixels      # => 300 (UInt32?)
image.height_in_pixels     # => 300
image.dimensions_in_pixels # => {300, 300}
```

| Tool       | Description |
| ---------- | ----------- |
| `ImageHeader`   | (**Default**) Gemma's header reader for PNG, GIF, JPEG (baseline and progressive), WebP and BMP. No external command. |
| `IdentifyCommand` | Runs ImageMagick's `identify` on the upload's first bytes. Opt-in; it needs ImageMagick installed. |

Choose a tool by overriding the class method:

```crystal
class PosterUploader < Gemma::Uploader
  include Gemma::UploaderFeatures::RecordImageDimensions

  def self.tool_used_to_read_dimensions : Gemma::UploaderFeatures::RecordImageDimensions::DimensionsTool
    Gemma::UploaderFeatures::RecordImageDimensions::DimensionsTool::IdentifyCommand
  end
end

PosterUploader.tool_used_to_read_dimensions # => IdentifyCommand
```

### Determine MIME Type

Chooses how the MIME type is detected.

```crystal
class DocumentUploader < Gemma::Uploader
  include Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool

  def self.tool_used_to_detect_mime_type : Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool::MimeTypeTool
    Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool::MimeTypeTool::FileCommand
  end
end

DocumentUploader.tool_used_to_detect_mime_type             # => FileCommand
DocumentUploader.upload_to_storage_named("permanent", file).mime_type # => "application/pdf"
```

| Tool          | Description |
| ------------- | ----------- |
| `FirstBytesOfFile`  | (**Default**) Gemma's built-in sniffer: JPEG, PNG, GIF, WebP, BMP, TIFF, HEIC/HEIF, AVIF, SVG, PDF, MP3, M4A, WAV, FLAC, Ogg, MP4, QuickTime, WebM, ZIP and UTF-8 text. Anything else gives `nil`. |
| `FileCommand`        | Runs the `file` command on the upload's first bytes. Opt-in; it needs `file` installed. |
| `FilenameExtension`        | The client filename's extension, through `MIME.from_filename?`. |
| `ContentTypeDeclaredByClient` | The client's declared `Content-Type`. |

`FilenameExtension` and `ContentTypeDeclaredByClient` are the client's claims, so Gemma uses them only for
bytes the sniffer does not recognize. Gemma keeps PNG, JPEG, GIF, WebP and
other image/, audio/, video/ and font/ types whose names contain neither
xml nor svg. It also keeps application/pdf, application/zip, application/json,
text/plain, text/csv and the Microsoft Office document types for DOC, DOCX,
XLS, XLSX, PPT and PPTX. Every other claim becomes `application/octet-stream`.

Both external commands have a 10-second deadline and a 64 KiB output cap.
Gemma runs `identify` on the first frame of recognized PNG, JPEG, GIF,
WebP, BMP and TIFF content. It uses ping mode and limits memory to 256 MiB,
mapped memory to 512 MiB and disk to 1 GiB.

### Custom metadata

Override `read_custom_metadata_from` to store your own fields. It reads the upload's
first bytes (`Gemma::NUMBER_OF_BYTES_READ_TO_DETECT_THE_FILE_TYPE`, 256 KiB) and sees the metadata found so
far. Built-in fields (`size`, `mime_type`, `width`, `height`, `filename`)
always come from the file and cannot be set this way.

```crystal
require "digest/sha256"

class SignedUploader < Gemma::Uploader
  def read_custom_metadata_from(first_bytes_of_file : IO, metadata : Gemma::FileMetadata) : Hash(String, String)
    {"signature" => Digest::SHA256.hexdigest(first_bytes_of_file.getb_to_end)}
  end
end

signed = SignedUploader.upload_to_storage_named("permanent", file)
signed.metadata.custom_metadata["signature"]
```

### Custom column formats

For a custom text format, define the reader and writer together on your uploader's attachment class. Use this reader for trusted database columns.

```crystal
class LegacyUploader < Gemma::Uploader
  class FileAttachment
    def json_for_database_column : String?
      attached_file.try { |stored| "#{stored.storage_name}:#{stored.storage_location}" }
    end

    def self.load_from_database_column(json : String) : self
      storage_name, storage_location = json.split(':', 2)
      new(Gemma::StoredFile.new(storage_location, storage_name))
    end
  end
end

LegacyUploader::FileAttachment.load_from_database_column("permanent:a1b2.png").json_for_database_column
```

## Contributing

1. Fork it (<https://github.com/crimson-knight/gemma/fork>)
2. Create your feature branch (`git checkout -b my-new-feature`)
3. Commit your changes (`git commit -am 'Add some feature'`)
4. Push to the branch (`git push origin my-new-feature`)
5. Create a new Pull Request

## Contributors

[See Gemma contributors](https://github.com/crimson-knight/gemma/graphs/contributors)
