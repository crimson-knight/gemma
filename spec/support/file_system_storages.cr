# Yields after pointing "temporary" and "permanent" at FileSystem storages under a
# fresh root, then restores Memory storages and removes the root.
def with_file_system_storages(& : String ->)
  root = temporary_root
  Gemma.configure do |config|
    config.temporary_storage = Gemma::Storage::FileSystem.new(root, subdirectory: "temporary")
    config.permanent_storage = Gemma::Storage::FileSystem.new(root, subdirectory: "permanent")
  end
  begin
    yield root
  ensure
    reset_storages
    FileUtils.rm_rf(root)
  end
end
