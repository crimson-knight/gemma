# Changelog

## Unreleased

- A file saved with a Grant record stays when the connection is lost while the
  database stores the row. The program cannot tell whether the row was stored,
  so the file is kept, and the record keeps its draft for another try.
- A Grant model that writes every column on each save now compares all of its
  attachments with the row first. When someone else has changed one, the save
  is refused with "was changed by someone else; reload and try again".
- `Gemma::Storage::FileSystem` puts a file and the names of its folders on the
  disk before `write_file` returns, so a power cut cannot take away a file that
  a saved row names. Each write waits for the disk.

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
