# Changelog

## 0.8.0

- Saved files survive until the outer transaction commits. Failed saves keep drafts for retry.
- Independent copies own their files. A conflicting edit returns a field error.
- Empty form fields keep existing attachments. Apps can clean up abandoned temporary uploads by age.
- S3 shows recognized PNG, JPEG, GIF and WebP images inline and downloads other files.
- Uploads enforce size limits from the first byte. Storage paths and signed link lifetimes are checked consistently.
- The public names describe the operations in full. See [the upgrade guide](UPGRADE-0.8.md) for the transition.
