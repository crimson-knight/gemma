# Changelog

## 0.8.1

- When a save fails at its last step, the commit, Gemma keeps the uploaded file.
  The database may have stored the row even though the app got an error, for
  example when the connection drops. Before, Gemma could delete a file that the
  saved row names. The record keeps its draft for another try, and Gemma logs the
  storage and location of the file it kept. If the row was not stored, that file
  is an extra one, and nothing removes it yet.
- A Grant model that writes every column on each save now compares all of its
  attachments with the row first. Before, a save of only the title could write
  back the name of a file that someone else had just replaced. That save is now
  refused with "was changed by someone else; reload and try again".
- `Gemma::Storage::FileSystem` returns from `write_file` once the file and the
  names of its folders are on the disk. Before, a power cut could possibly take
  away a file that a saved row names. Each write now waits for the disk.
- A save that changes files runs in a savepoint of its own, one SAVEPOINT and one
  RELEASE more. If a callback raises after the row was written and the app
  handles the error, the row goes back to its previous file.
- The deprecated `commit_save` and `commit_destroy` delete files after the open
  transaction commits, as `save` and `destroy` do. The deprecated `undo` keeps
  the new file.
- The Grant guide connects SQLite with `synchronous: "full"`, so that a power cut
  cannot undo a commit after the replaced file was deleted.

## 0.8.0

- Saved files survive until the outer transaction commits. Failed saves keep drafts for retry.
- Independent copies own their files. A conflicting edit returns a field error.
- Empty form fields keep existing attachments. Apps can clean up abandoned temporary uploads by age.
- Unnamed, forward-only uploads keep every byte. An empty stream counts as a file.
- The built-in detector recognizes embedded and prefixed SVG tags. An XML prologue without a visible SVG tag yields `application/xml`. HTML pages keep their `text/plain` classification.
- The `file` and `identify` analyzers allow 10 seconds and 65,536 output bytes. Missing commands now also raise a subtype of `FileAnalysisFailedError`.
- Local storage refuses symlinks even within the storage directory. With no subdirectory, addresses are private server paths.
- Signed `FileMetadata` arguments are deprecated. Use `UInt64` for byte counts and `UInt32` for pixel dimensions.
- S3 shows recognized PNG, JPEG, GIF and WebP images inline and downloads other files.
- Uploads enforce size limits from the first byte. Storage paths and signed link lifetimes are checked consistently.
- The public names describe the operations in full. See [the upgrade guide](UPGRADE-0.8.md) for the transition.
