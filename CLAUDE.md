# Gemma Project Guide for Claude Code

## Project Overview

Gemma is a Crystal file attachment toolkit inspired by Ruby's Shrine gem. It provides a flexible and powerful system for handling file uploads, storage, and management in Crystal applications. This project is a fork from JetRockets' shrine.cr, now maintained to provide comprehensive file attachment capabilities for Crystal frameworks.

## Core Architecture

### Main Components

1. **Gemma module and `Gemma::Uploader`** (`src/gemma.cr`, `src/gemma/uploader.cr`)
   - `Gemma` holds settings and module functions (`Gemma.configure`, `Gemma.upload`)
   - `Gemma::Uploader` streams uploads, detects MIME type and size from the bytes
   - Apps subclass `Gemma::Uploader` and include plugin modules

2. **Storage Adapters** (`src/gemma/storage/`)
   - `FileSystem`: Local file storage
   - `Memory`: In-memory storage (mainly for testing)
   - `S3`: AWS S3 and compatible services (DigitalOcean Spaces, Minio)

3. **UploadedFile** (`src/gemma/uploaded_file.cr`)
   - Represents uploaded files with metadata
   - Provides methods for file operations (download, delete, url, etc.)
   - JSON serializable for database storage

4. **Attacher** (`src/gemma/attacher.cr`)
   - Manages file attachment lifecycle
   - Handles promotion from cache to permanent storage

5. **Grant ORM Integration** (`src/gemma/grant/`)
   - Complete ActiveStorage-like integration for Grant ORM
   - Provides `has_one_attached` and `has_many_attached` macros
   - Includes comprehensive validation system

## Build and Test Commands

Use Crystal Alpha 1.22.3-incremental-12, Minecart 2025.11.25.15 and amber-lsp from Amber CLI 2.0.33.
The suite uses Crystal's standard spec framework. Run from the checkout root.

```sh
minecart install --frozen --skip-postinstall --skip-ai-docs --skip-ai-assistant
crystal-alpha spec
crystal-alpha spec --order random
crystal-alpha tool format --check src spec examples
amber-lsp check --since origin/master --root "$PWD"
crystal-alpha docs
```

The default-order suite is available locally with `crystal-alpha spec`.
To repeat a shuffled run, pass the printed seed to `--order`. Fetch the base
branch before linting. Substitute its commit for `origin/master` when needed.

## Key Implementation Details

### Storage Configuration

```crystal
Gemma.configure do |config|
  # File system storage
  config.storages["cache"] = Gemma::Storage::FileSystem.new("uploads", prefix: "cache")
  config.storages["store"] = Gemma::Storage::FileSystem.new("uploads")
  
  # S3 storage
  client = Gemma::Storage::S3::Client.new("region", "key", "secret")
  config.storages["s3"] = Gemma::Storage::S3.new(
    bucket: "my-bucket",
    client: client,
    prefix: "uploads"
  )
end
```

### Custom Uploaders

Create custom uploaders by inheriting from `Gemma::Uploader`:

```crystal
class ImageUploader < Gemma::Uploader
  include Gemma::Plugins::StoreDimensions

  def generate_location(metadata : Gemma::Metadata) : String
    File.join("images", super)
  end
end
```

### Grant ORM Integration

Grant 0.32.6 provides its own SQLite engine. Load
`grant/adapter/sqlite/grant_engine` and reuse the app's primary connection.
See [Grant setup](GRANT_INTEGRATION.md) for the migration and storage settings.

1. **Attachment Macros**: `has_one_attached` and `has_many_attached`
2. **Validation System**: File size, content type, dimensions, presence
3. **Automatic Cleanup**: Old files deleted when replaced
4. **JSON Storage**: The file's JSON in a TEXT column the macro declares

Example usage:
```crystal
class User < Grant::Base
  connection primary
  table users

  include Gemma::Grant::Attachable

  column id : Int64, primary: true
  has_one_attached :avatar # declares avatar_data (TEXT)
end
```

Assignment caches; `before_save` promotes and writes the column; replaced
and cached files are deleted in `after_save_commit`; a rollback deletes the
promoted file. Validators are `validates_attachment_*_of` Grant rules.

## Common Tasks and Solutions

### Adding New Storage Adapter

1. Create new file in `src/gemma/storage/`
2. Inherit from `Gemma::Storage::Base`
3. Implement required methods: `upload`, `open`, `exists?`, `delete`, `url`
4. Add tests in `spec/gemma/storage/`

### Creating New Plugin

1. Create a module in `src/gemma/plugins/` that overrides uploader methods
   (`extract_metadata`, `detect_mime_type`) and calls `super`
2. Put class-level methods in a nested `ClassMethods` module, extended from
   the plugin's `macro included`; settings are class methods an uploader overrides
3. Apps `include` the module in a `Gemma::Uploader` subclass
4. Add specs in `spec/gemma/plugins/`

### Fixing Segmentation Faults

Common causes and solutions:
- **Nil handling**: Always use safe navigation (`?.`) or nil checks
- **Extension extraction**: Fixed in `src/gemma/uploaded_file.cr`
- **File operations**: Ensure files exist before operations

### Working with Crystal Macros

Crystal macros differ from Ruby metaprogramming:
- No named parameters in macros
- Use `{{name.id}}` for interpolation
- Escape with `\{{}}` when needed inside strings
- Be careful with nested macros

## Important Files and Their Purposes

- **src/gemma.cr**: Main Gemma class with core upload logic
- **src/gemma/uploaded_file.cr**: File representation and operations
- **src/gemma/storage/**: Storage adapter implementations
- **src/gemma/grant/attachable.cr**: Grant ORM integration macros
- **src/gemma/grant/validators.cr**: Validation helpers
- **spec/**: Crystal specs
- **examples/**: Usage examples for different scenarios
- **GRANT_COMPLETE_GUIDE.md**: Comprehensive Grant integration documentation

## Debugging Tips

1. **Use Log module**: The project uses Crystal's Log module
   ```crystal
   Log.debug { "Debug message" }
   Log.info { "Info message" }
   ```

2. **Test isolation**: Tests use `clear_storages` helper to reset state

3. **Metadata inspection**: Use `pp uploaded_file.metadata` to inspect file metadata

4. **Storage debugging**: Memory storage useful for testing without filesystem

## Integration with Web Frameworks

### Amber Framework
```crystal
def create
  file = params.files["avatar"]
  uploaded = Gemma.upload(file.file, "store", 
    metadata: { "filename" => file.filename })
end
```

### Lucky Framework
Similar pattern, adapt to Lucky's parameter handling.

## CI/CD Considerations

- Each pull request runs the suite once in shuffled order, then runs
  `examples/grant_usage.cr` and `examples/grant_with_validations.cr`.
  A separate run exercises `spec/gemma/storage/s3_minio_spec.cr` against MinIO.
- The lint job checks formatting and runs `amber-lsp check` against the pull
  request base or the previous push tip. Blocking findings fail the job.
- `guardian.yml` runs the corresponding specs when source or spec files change.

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
crystal-alpha spec --example "has_one_attached"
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
3. **Metadata System**: Flexible key-value storage for file information
4. **Grant Integration**: Seamless ORM integration with familiar Rails-like API

## Performance Considerations

- Use `move: true` when promoting files to avoid copying
- Memory storage is fastest for testing
- S3 storage supports direct uploads for large files
- File operations are IO-bound, consider background jobs for large uploads

## Security Best Practices

1. Always validate file types and sizes
2. Store files outside web root
3. Generate unique, unpredictable file names
4. Use signed URLs for private files
5. Implement rate limiting for uploads
6. Scan uploads for malware in production

Remember: Gemma is designed to be flexible and extensible. When in doubt, check the tests and examples for implementation patterns.
