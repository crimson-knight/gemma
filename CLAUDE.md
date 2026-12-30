# Gemma Project Guide for Claude Code

## Project Overview

Gemma is a Crystal file attachment toolkit inspired by Ruby's Shrine gem. It provides a flexible and powerful system for handling file uploads, storage, and management in Crystal applications. This project is a fork from JetRockets' shrine.cr, now maintained to provide comprehensive file attachment capabilities for Crystal frameworks.

## Core Architecture

### Main Components

1. **Gemma module and `Gemma::Uploader`** (`src/gemma.cr`, `src/gemma/uploader.cr`)
   - `Gemma` holds settings and module functions (`Gemma.configure`, `Gemma.upload_to_storage_named`)
   - `Gemma::Uploader` streams uploads, detects MIME type and size from the bytes
   - Apps subclass `Gemma::Uploader` and include plugin modules

2. **Storage Adapters** (`src/gemma/storage/`)
   - `FileSystem`: Local file storage
   - `Memory`: In-memory storage (mainly for testing)
   - `S3`: AWS S3 and compatible services (DigitalOcean Spaces, Minio)

3. **StoredFile** (`src/gemma/stored_file.cr`)
   - Represents uploaded files with metadata
   - Provides methods for file operations (download, delete, url, etc.)
   - JSON serializable for database storage

4. **FileAttachment** (`src/gemma/file_attachment.cr`)
   - Manages file attachment lifecycle
   - Handles promotion from cache to permanent storage

5. **Grant ORM Integration** (`src/gemma/grant/`)
   - Complete ActiveStorage-like integration for Grant ORM
   - Provides `has_one_attached_file` and `has_many_attached_files` macros
   - Includes comprehensive validation system

## Build and Test Commands

Use Crystal Alpha 1.22.3-incremental-12, Minecart 2025.11.25.15 and amber-lsp from Amber CLI 2.0.33.
The suite uses Crystal's standard spec framework. Run from the checkout root.

```sh
minecart install --frozen --skip-postinstall --skip-ai-docs --skip-ai-assistant
crystal-alpha spec
crystal-alpha spec --order random
crystal-alpha tool format --check src spec examples
BASE=$(git rev-parse origin/master) ruby scripts/check_lint_baseline.rb
ruby scripts/ci_spec_parts.rb
ruby -e 'Dir["scripts/*_test.rb"].sort.each { |file| require File.expand_path(file) }'
crystal-alpha docs
```

To repeat a shuffled run, pass the printed seed to `--order`. Fetch the base
branch before linting. The lint job runs amber-lsp against the 0.8 release
base and compares counts in `scripts/lint_baseline.txt`. Later changes also
need clean diagnostics against the PR base, including previously listed
methods. After adding proof, run `ruby scripts/check_lint_baseline.rb --write`
to remove resolved entries. The command refuses new or increased findings.

## Key Implementation Details

### Storage Configuration

```crystal
Gemma.configure do |config|
  # File system storage
  config.temporary_storage = Gemma::Storage::FileSystem.new("uploads", subdirectory: "temporary")
  config.permanent_storage = Gemma::Storage::FileSystem.new("uploads")

  # S3 storage
  client = Gemma::Storage::S3::Client.new("region", "key", "secret")
  archive = Gemma::Storage::S3.new(
    bucket_name: "my-bucket",
    client: client,
    key_prefix: "uploads"
  )
  config.register_additional_storage_named("s3", archive)
end
```

### Custom Uploaders

Create custom uploaders by inheriting from `Gemma::Uploader`:

```crystal
class ImageUploader < Gemma::Uploader
  include Gemma::UploaderFeatures::RecordImageDimensions

  def generate_storage_location_for(metadata : Gemma::FileMetadata) : String
    File.join("images", super)
  end
end
```

### Grant ORM Integration

Grant 0.32.6 provides its own SQLite engine. Load
`grant/adapter/sqlite/grant_engine` and reuse the app's primary connection.
See [Grant setup](GRANT_INTEGRATION.md) for the migration and storage settings.

1. **Attachment Macros**: `has_one_attached_file` and `has_many_attached_files`
2. **Validation System**: File size, content type, dimensions, presence
3. **Automatic Cleanup**: Replaced files retire after the outermost commit
4. **JSON Storage**: The file's JSON in a TEXT column the macro declares

Example usage:
```crystal
class User < Grant::Base
  connection primary
  table users

  include Gemma::Grant::ModelWithAttachedFiles

  column id : Int64, primary: true
  has_one_attached_file :avatar # declares avatar_data (TEXT)
end
```

Assignment caches the upload. The `around_save` callback promotes it and writes
the column. The outermost commit retires replaced files and owned drafts.
A certain rollback deletes the promoted file; after a failed COMMIT it stays. Validators are `validates_attached_file_*_of` Grant rules.

## Common Tasks and Solutions

### Adding New Storage Adapter

1. Create new file in `src/gemma/storage/`
2. Inherit from `Gemma::Storage::Base`
3. Implement required methods: `write_file`, `open_file_for_reading`, `does_file_exist_at?`, `delete_file_at`, `url_of_file_at`
4. Add tests in `spec/gemma/storage/`

### Creating an uploader feature

1. Create a module in `src/gemma/uploader_features/` that overrides uploader methods
   (`read_metadata_from`, `detect_mime_type_from`) and calls `super`
2. Put class-level methods in a nested `ClassMethods` module, extended from
   the plugin's `macro included`; settings are class methods an uploader overrides
3. Apps `include` the module in a `Gemma::Uploader` subclass
4. Add specs in `spec/gemma/uploader_features/`

### Fixing Segmentation Faults

Common causes and solutions:
- **Nil handling**: Always use safe navigation (`?.`) or nil checks
- **Extension extraction**: Fixed in `src/gemma/stored_file.cr`
- **File operations**: Ensure files exist before operations

### Working with Crystal Macros

Crystal macros differ from Ruby metaprogramming:
- Use `uploaded_with:` and `name_of_one_file:` to customize the attachment macros
- Use `{{attachment_name.id}}` for interpolation
- Escape with `\{{}}` when needed inside strings
- Be careful with nested macros

## Important Files and Their Purposes

- **src/gemma.cr**: Main Gemma class with core upload logic
- **src/gemma/stored_file.cr**: File representation and operations
- **src/gemma/storage/**: Storage adapter implementations
- **src/gemma/grant/model_with_attached_files.cr**: Grant ORM integration macros
- **src/gemma/grant/attached_file_validation_rules.cr**: Validation helpers
- **spec/**: Crystal specs
- **examples/**: Usage examples for different scenarios
- **GRANT_COMPLETE_GUIDE.md**: Comprehensive Grant integration documentation

## Debugging Tips

1. **Use Log module**: The project uses Crystal's Log module
   ```crystal
   Log.debug { "Debug message" }
   Log.info { "Info message" }
   ```

2. **Test isolation**: Tests use `reset_storages` helper to reset state

3. **FileMetadata inspection**: Use `stored_file.metadata` to inspect file metadata

4. **Storage debugging**: Memory storage useful for testing without filesystem

## Integration with Web Frameworks

### Amber Framework
```crystal
def create
  file = params.files["avatar"]
  stored_file = Gemma.upload_to_permanent_storage(file)
end
```

### Lucky Framework
Similar pattern, adapt to Lucky's parameter handling.

## CI/CD Considerations

- Require **Required checks** on pull requests. Markdown-only changes run the
  document jobs, including the previous and current caller apps. Other changes
  also run the balanced suite, both Grant examples, MinIO, format, naming,
  amber-lsp and the minimum Crystal build. Tags, release branches and manual
  CI runs include the full suite and examples on Apple silicon.
- Download the timing artifacts and sum JUnit testcase seconds by spec path
  to refresh `scripts/ci_spec_times.json`. New files use the median.
- Run **Library release** with library, version and full commit or send a
  `library-release` repository dispatch with the same client payload fields.
  Gemma verifies the tag and tests the release in the runner checkout.
- Publishing uses the GitHub Actions source in Settings → Pages.

## Useful Chroma Memory Lookups

The Grant integration documentation has been stored in Chroma memory. To retrieve:

1. Basic usage: Search for "Grant ORM attachment usage"
2. Validations: Search for "Grant attachment validators"
3. Examples: Search for "Grant attachment examples"
4. Migration guides: Search for "Grant attachment migrations"

## Contributing Guidelines

1. Fork the repository
2. Create feature branch
3. Write tests for new features
4. Ensure all tests pass
5. Run the amber-lsp command above
6. Submit pull request

## Support and Resources

- **GitHub Issues**: Report bugs and request features
- **Documentation**: README.md and GRANT_COMPLETE_GUIDE.md
- **Examples**: Check `examples/` directory for usage patterns
- **Tests**: Read test files for implementation examples

## Quick Reference

### Test a specific feature
```bash
crystal-alpha spec --example "has_one_attached_file"
```

### Check what's in uploads directory
```bash
ls -la uploads/
```

### Run Grant integration tests
```bash
crystal-alpha spec spec/integration/grant_attachment_spec.cr spec/integration/grant_lifecycle_spec.cr
```

### Run the Grant examples
```bash
crystal-alpha run examples/grant_usage.cr
crystal-alpha run examples/grant_with_validations.cr
```

## Architecture Decisions

1. **Plugin System**: Allows extending functionality without modifying core
2. **Storage Abstraction**: Easy to add new storage backends
3. **FileMetadata System**: Flexible key-value storage for file information
4. **Grant Integration**: Seamless ORM integration with familiar Rails-like API

## Performance Considerations

- Allow space for both copies until the outer transaction commits.
- Memory storage is fastest for testing
- S3 stages uploads in a temporary file while computing the payload hash
- File operations are IO-bound, consider background jobs for large uploads

## Security Best Practices

1. Always validate file types and sizes
2. Store files outside web root
3. Generate unique, unpredictable file names
4. Use signed URLs for private files
5. Implement rate limiting for uploads
6. Scan uploads for malware in production

Remember: Gemma is designed to be flexible and extensible. When in doubt, check the tests and examples for implementation patterns.
