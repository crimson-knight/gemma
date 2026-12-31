# Attach files to a Grant model

Gemma works on its own. To persist attachments on a Grant model, add both
shards to the application. This setup uses Crystal Alpha 1.22.3 and the
SQLite engine included in Grant 0.32.6.

```yaml
dependencies:
  gemma:
    github: crimson-knight/gemma
    commit: <verified full commit for Gemma 0.8.2>
  grant:
    github: crimson-knight/grant
    commit: 2d187a4f2e6a9daa7664a34aa90c6786dc3f46b2 # v0.32.6
```

Run `minecart install` and commit the resulting `shard.lock`. Use
`minecart install --frozen` on subsequent builds.

## Set up the connection and storage

A generated Amber SQLite app registers `primary` in `config/database.cr`.
Keep that registration. For a standalone app, create the `db` directory
and register the connection once at startup.

```crystal
require "grant"
require "grant/adapter/sqlite/grant_engine"

Grant::Connections << Grant::Adapter::Sqlite.new(
  name: "primary",
  url: "sqlite3:./db/development.db",
  pragmas: {synchronous: "full"}
)
```

Set `synchronous: "full"` in every SQLite app that keeps files, also in the
registration Amber generated. With Grant's default, `"normal"`, a power cut can
undo the newest commits. Gemma may already have deleted the file such a commit
replaced, so the row would name a missing file again. With `"full"`, each commit
is on the disk before Gemma deletes anything. Saves take a little longer.

Configure Gemma at startup, for example in `config/initializers/gemma.cr`.
Keep temporary and permanent files in separate directories.

```crystal
require "gemma"
require "gemma/grant"

Gemma.configure do |config|
  config.temporary_storage = Gemma::Storage::FileSystem.new("uploads", subdirectory: "temporary")
  config.permanent_storage = Gemma::Storage::FileSystem.new("uploads", subdirectory: "permanent")
end
```

## Add the columns and model

For an existing `users` table with an integer primary key and a
`first_name` column, apply this SQL in a migration.

```sql
ALTER TABLE users ADD COLUMN avatar_data TEXT;
ALTER TABLE users ADD COLUMN documents_data TEXT;
```

Each macro declares its own Grant column and converter. The database
stores a JSON object for the avatar and a JSON array for the documents.

```crystal
class User < Grant::Base
  connection primary
  table users

  column id : Int64, primary: true
  column first_name : String?

  include Gemma::Grant::ModelWithAttachedFiles
  include Gemma::Grant::AttachedFileValidationRules

  has_one_attached_file :avatar
  has_many_attached_files :documents

  validates_attached_file_type_of :avatar, list_of_accepted_mime_types: ["image/jpeg", "image/png"]
  validates_attached_file_count_of :documents, maximum_number_of_files: 10
end
```

## Save and reload

Assignment reads the stream immediately, so a file can close before the save.
Use `save!` when a failed save should raise. Use `save` and inspect
`user.errors` to show validation feedback on a form.

```crystal
user = User.new(first_name: "Jo")
File.open("avatar.png") { |file| user.avatar = file }
File.open("contract.pdf") { |file| user.add_document(file) }
user.save!

saved = User.find!(user.id)
saved.url_of_avatar
saved.list_of_documents.map(&.url)

saved.avatar = nil
saved.remove_document(saved.list_of_documents.first)
saved.save!
```

A blank string or a nameless, zero-byte field keeps the file. A nameless part with bytes uploads normally. Use `remove_avatar` to clear it. If a
concurrent edit changed the same attachment, `save` returns `false` and
`errors[:avatar]` says “was changed by someone else; reload and try again”.
Reload discards the draft. Use `clone` for an independent draft of this row
and `dup` for a new row with its own files.

At app start and daily, call `Gemma.delete_temporary_files_older_than(2.days)` on
temporary Memory or FileSystem storage. Choose an age longer than a form
can stay open. S3 serves only recognized PNG, JPEG, GIF and WebP inline.
All other files download as `application/octet-stream`.

When Gemma cannot tell whether the database stored a row, it keeps the new file
and logs a warning with its storage and location. Nothing removes such extra
files from permanent storage today. Before you delete one, check that no row
names its location.

MySQL commits the open transaction at a schema change such as `ALTER TABLE`. If
your code raises an error afterward, the row stays stored, and Gemma keeps its
file. The replaced file stays too, as an extra file. Run schema changes in a
migration of their own, so that an error can still undo the whole transaction.

`save` answers `false`, and `save!` raises `Grant::RecordNotSaved`, when a save
that changes files was undone. This also holds when an `around_save` of your own
handles the error that a later callback raised. The whole write is undone, the
title as well as the file, `errors[:base]` says "The record was not saved because
an error stopped the save", and the record keeps its values and draft for another
try.

To run the same workflow from the Gemma checkout, use
`crystal-alpha run examples/grant_usage.cr`. It creates its own in-memory
database and verifies that both files stay available until the removal commits.

See the [complete guide](GRANT_COMPLETE_GUIDE.md) for validation, custom
uploaders, Amber forms, transaction behavior and troubleshooting.

## Find records whose file is missing

Versions before 0.8.1 could leave a saved record without its file. These lines
list every such record. They read a single file and a list of files.

```crystal
User.find_each do |user|
  [user.avatar, *user.list_of_documents].compact.each do |file|
    next if file.exists_in_storage?
    puts "User #{user.id} misses #{file.storage_location} (#{file.original_filename})"
  end
end
```

If the file went missing after someone else saved only the title, the newer
upload may still be in permanent storage. No record names it. For local storage,
these lines print the path of every file that no user names. When several models
share the storage, add the files of each one to `list_of_named_locations`.

```crystal
list_of_named_locations = Set(String).new
User.find_each do |user|
  [user.avatar, *user.list_of_documents].compact.each { |file| list_of_named_locations << file.storage_location }
end

folder = "uploads/permanent"
Dir.glob("#{folder}/**/*") do |path|
  next if File.directory?(path)
  puts path unless list_of_named_locations.includes?(Path[path].relative_to(folder).to_s)
end
```

Open the files it prints and choose the right one. Then attach it again, with the
record's id and that path. In a list, remove the missing file and add the found one.

```crystal
user = User.find!(id_of_the_user)
File.open(path_of_the_avatar) { |file| user.avatar = file }

missing_document = user.list_of_documents.find! { |file| !file.exists_in_storage? }
user.remove_document(missing_document)
File.open(path_of_the_document) { |file| user.add_document(file) }
user.save!
```

This makes a new copy, so the file you opened can be deleted afterward. If the
file went missing after a lost database connection, it was deleted. Restore it
from a backup, or upload it again.
