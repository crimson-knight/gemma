require "../../spec_helper"

private def file_system_storage(root : String, subdirectory : String? = nil, file_permissions : UInt16 = Gemma::Storage::FileSystem::DEFAULT_FILE_PERMISSIONS, directory_permissions : UInt16 = Gemma::Storage::FileSystem::DEFAULT_DIRECTORY_PERMISSIONS) : Gemma::Storage::FileSystem
  Gemma::Storage::FileSystem.new(
    directory: root,
    subdirectory: subdirectory,
    file_permissions: file_permissions,
    directory_permissions: directory_permissions
  )
end

# Yields a fresh storage root and removes it afterwards.
private def with_root(&)
  root = temporary_root
  begin
    yield root
  ensure
    FileUtils.rm_rf(root)
  end
end

# Notes each flush while an example listens: the flushed path, and whether the
# watched file already had its final name.
class File
  record NotedFlush, path : String, published : Bool

  class_property watched_destination : String?
  class_getter list_of_noted_flushes = [] of NotedFlush
  class_property folder_flush_answer : Errno?

  def fsync(flush_metadata : Bool = true) : Nil
    super
    if destination = File.watched_destination
      File.list_of_noted_flushes << NotedFlush.new(path, File.exists?(destination))
      if (answer = File.folder_flush_answer) && File.directory?(path)
        raise IO::Error.from_os_error("Error syncing file", answer)
      end
    end
  end
end

# Returns the flushes that happen while the block writes *destination*.
private def flushes_while_writing(destination : String, &) : Array(File::NotedFlush)
  File.list_of_noted_flushes.clear
  File.watched_destination = destination
  yield
  File.list_of_noted_flushes.dup
ensure
  File.watched_destination = nil
  File.folder_flush_answer = nil
end

describe Gemma::Storage::FileSystem do
  describe ".new" do
    it "puts the names of a new storage directory on the disk" do
      with_root do |root|
        Dir.mkdir_p(root)
        directory = File.join(root, "uploads")
        flushes = flushes_while_writing(directory) { file_system_storage(directory, subdirectory: "permanent") }
        flushes.map(&.path).should eq([root, directory])
      end
    end

    context "at the boundary of a directory that already exists" do
      it "flushes nothing" do
        with_root do |root|
          directory = File.join(root, "uploads")
          file_system_storage(directory, subdirectory: "permanent")
          flushes_while_writing(directory) { file_system_storage(directory, subdirectory: "permanent") }.should be_empty
        end
      end
    end

    context "just past the boundary of a directory that already exists" do
      it "raises when the disk fails to keep the new name" do
        with_root do |root|
          Dir.mkdir_p(root)
          directory = File.join(root, "uploads")
          flushes_while_writing(directory) do
            File.folder_flush_answer = Errno::EIO
            expect_raises(IO::Error, /\AError syncing file/) { file_system_storage(directory) }
          end
        end
      end
    end
  end

  it "keeps the original directory and normalizes the host separator" do
    with_root do |root|
      Dir.mkdir_p(root)
      storage = Dir.cd(root) { file_system_storage("images", subdirectory: "items") }
      storage.absolute_storage_directory.should eq(File.join(File.realpath(root), "images", "items"))
      storage.url_of_file_at("one", host: "https://example.com///").should eq("https://example.com/items/one")
      storage.url_of_file_at("one", host: "https://example.com").should eq("https://example.com/items/one")
    end
  end

  it "prunes expired folders only when configured" do
    with_root do |root|
      {false, true}.each do |prune|
        storage = Gemma::Storage::FileSystem.new(root, delete_empty_directories: prune)
        storage.write_file(fakeio("old"), "folder/deep/old")
        storage.delete_files_modified_before(Time.utc + 1.second).should eq(1_u64)
        Dir.exists?(File.join(root, "folder")).should eq(!prune)
        Dir.exists?(root).should be_true
      end
    end
  end

  describe "#initialize" do
    context "without a prefix" do
      it "expands the directory" do
        with_root do |root|
          file_system_storage(root).absolute_storage_directory.should eq(File.expand_path(root))
        end
      end

      it "creates the given directory" do
        with_root do |root|
          File.directory?(file_system_storage(root).absolute_storage_directory).should be_true
        end
      end
    end

    context "with a prefix" do
      it "expands the directory" do
        with_root do |root|
          file_system_storage(root, subdirectory: "prefix").absolute_storage_directory.should eq(File.expand_path(File.join(root, "prefix")))
        end
      end

      it "creates the given directory" do
        with_root do |root|
          File.directory?(file_system_storage(root, subdirectory: "prefix").absolute_storage_directory).should be_true
        end
      end

      it "refuses a prefix that climbs out with .." do
        with_root do |root|
          expect_raises(ArgumentError, %(FileSystem subdirectory "../elsewhere" must be a relative path without `..`)) { file_system_storage(root, subdirectory: "../elsewhere") }
          expect_raises(ArgumentError, %(FileSystem subdirectory "cache/../../elsewhere" must be a relative path without `..`)) { file_system_storage(root, subdirectory: "cache/../../elsewhere") }
        end
      end

      it "refuses an internal link in the configured subdirectory" do
        with_root do |root|
          Dir.mkdir_p(File.join(root, "real"))
          File.symlink(File.join(root, "real"), File.join(root, "alias"))
          expect_raises(ArgumentError, %(FileSystem subdirectory "alias/new" contains a symlink)) do
            file_system_storage(root, subdirectory: "alias/new")
          end
          Dir.exists?(File.join(root, "real/new")).should be_false
        end
      end

      it "creates nothing outside when a prefix runs through a symlink" do
        with_root do |root|
          outside = temporary_root
          Dir.mkdir_p(outside)
          Dir.mkdir_p(root)
          begin
            File.symlink(outside, File.join(root, "linked"))

            expect_raises(ArgumentError, %(FileSystem subdirectory "linked/nested" contains a symlink)) { file_system_storage(root, subdirectory: "linked/nested") }
            Dir.exists?(File.join(outside, "nested")).should be_false
          ensure
            FileUtils.rm_rf(outside)
          end
        end
      end

      it "refuses every operation once the prefix is swapped for a symlink" do
        with_root do |root|
          outside = temporary_root
          Dir.mkdir_p(outside)
          begin
            storage = file_system_storage(root, subdirectory: "cache")
            FileUtils.rm_rf(storage.absolute_storage_directory)
            File.symlink(outside, storage.absolute_storage_directory)

            expect_raises(Gemma::InvalidStorageLocationError, %(location "planted.txt": the storage subdirectory contains a symlink)) { storage.write_file(fakeio("pwn"), "planted.txt") }
            File.exists?(File.join(outside, "planted.txt")).should be_false
          ensure
            FileUtils.rm_rf(outside)
          end
        end
      end

      it "refuses a prefix that is a symlink to a directory outside" do
        with_root do |root|
          outside = temporary_root
          Dir.mkdir_p(outside)
          Dir.mkdir_p(root)
          begin
            File.symlink(outside, File.join(root, "linked"))

            expect_raises(ArgumentError, %(FileSystem subdirectory "linked" contains a symlink)) { file_system_storage(root, subdirectory: "linked") }
          ensure
            FileUtils.rm_rf(outside)
          end
        end
      end
    end

    it "sets the default directory permissions" do
      with_root do |root|
        file_permissions(file_system_storage(root).absolute_storage_directory).should eq(Gemma::Storage::FileSystem::DEFAULT_DIRECTORY_PERMISSIONS)
      end
    end

    it "sets 0o500 directory permissions" do
      with_root do |root|
        file_permissions(file_system_storage(root, directory_permissions: 0o500).absolute_storage_directory).should eq(0o500)
      end
    end
  end

  describe "#write_file" do
    it "puts the bytes on the disk before the final name, then every folder up to the storage directory" do
      with_root do |root|
        storage = file_system_storage(root)
        top = storage.absolute_storage_directory
        destination = File.join(top, "one", "two", "photo")
        flushes = flushes_while_writing(destination) { storage.write_file(fakeio("bytes"), "one/two/photo") }

        flushes.size.should eq(4)
        flushes.first.path.should start_with("#{destination}.")
        flushes.first.path.should end_with(".gemma-upload")
        flushes.map(&.published).should eq([false, true, true, true])
        flushes.skip(1).map(&.path).should eq([File.join(top, "one", "two"), File.join(top, "one"), top])
      end
    end

    context "at the boundary of what a file system can flush" do
      it "writes where a folder cannot be flushed" do
        with_root do |root|
          storage = file_system_storage(root)
          {Errno::EINVAL, Errno::EACCES, Errno.new(LibC::ENOTSUP)}.each do |answer|
            flushes_while_writing(File.join(root, answer.to_s)) do
              File.folder_flush_answer = answer
              storage.write_file(fakeio("bytes"), answer.to_s)
            end
            File.read(File.join(root, answer.to_s)).should eq("bytes")
          end
        end
      end
    end

    context "just past the boundary of what a file system can flush" do
      it "raises and keeps the complete file when the disk fails to keep the folder" do
        with_root do |root|
          storage = file_system_storage(root)
          flushes_while_writing(File.join(root, "photo")) do
            File.folder_flush_answer = Errno::EIO
            expect_raises(IO::Error, /\AError syncing file/) { storage.write_file(fakeio("bytes"), "photo") }
          end
          Dir.children(root).should eq(["photo"])
          File.read(File.join(root, "photo")).should eq("bytes")
        end
      end
    end

    it "creates subdirectories" do
      with_root do |root|
        storage = file_system_storage(root)
        storage.write_file(FakeIO.new, "a/a/a.jpg")

        storage.does_file_exist_at?("a/a/a.jpg").should be_true
      end
    end

    it "copies the full file content" do
      with_root do |root|
        storage = file_system_storage(root)
        storage.write_file(FakeIO.new("A" * 20_000), "foo.jpg")

        input = storage.open_file_for_reading("foo.jpg")
        begin
          input.size.should eq(20_000)
        ensure
          input.close
        end
      end
    end

    it "sets 0o600 file permissions" do
      with_root do |root|
        storage = file_system_storage(root, file_permissions: 0o600)
        storage.write_file(FakeIO.new, "foo.jpg")

        file_permissions(storage.open_file_for_reading("foo.jpg").path).should eq(0o600)
      end
    end

    it "sets 0o744 directory permissions on intermediate directories" do
      with_root do |root|
        storage = file_system_storage(root, directory_permissions: 0o744)
        storage.write_file(FakeIO.new, "a/b/c/file.jpg")

        file_permissions("#{storage.absolute_storage_directory}/a").should eq(0o744)
        file_permissions("#{storage.absolute_storage_directory}/a/b").should eq(0o744)
        file_permissions("#{storage.absolute_storage_directory}/a/b/c").should eq(0o744)
      end
    end

    it "leaves the source IO open" do
      with_root do |root|
        source = tempfile("file")
        file_system_storage(root).write_file(source, "foo.jpg")

        source.closed?.should be_false
        source.close
      end
    end

    it "refuses an id that climbs out of the directory and writes nothing" do
      with_root do |root|
        storage = file_system_storage(root, subdirectory: "store")

        expect_raises(Gemma::InvalidStorageLocationError, %(location "../escaped.txt" resolves outside the storage directory)) { storage.write_file(fakeio("pwn"), "../escaped.txt") }
        File.exists?(File.join(root, "escaped.txt")).should be_false
      end
    end
  end

  describe "#open_file_for_reading" do
    it "opens the stored file for reading" do
      with_root do |root|
        storage = file_system_storage(root)
        storage.write_file(fakeio("content"), "foo.txt")

        input = storage.open_file_for_reading("foo.txt")
        begin
          input.gets_to_end.should eq("content")
        ensure
          input.close
        end
      end
    end

    it "raises Gemma::FileNotFoundInStorageError for a missing file" do
      with_root do |root|
        expect_raises(Gemma::FileNotFoundInStorageError, %(file "missing.txt" not found on storage)) { file_system_storage(root).open_file_for_reading("missing.txt") }
      end
    end

    it "refuses an id that climbs out of the directory" do
      with_root do |root|
        expect_raises(Gemma::InvalidStorageLocationError, %(location "../../../../etc/hosts" resolves outside the storage directory)) { file_system_storage(root).open_file_for_reading("../../../../etc/hosts") }
      end
    end
  end

  describe "#url_of_file_at" do
    it "returns the full path without a prefix" do
      with_root do |root|
        storage = file_system_storage(root)
        storage.write_file(fakeio, "foo.jpg")

        storage.url_of_file_at("foo.jpg").should eq("#{storage.absolute_storage_directory}/foo.jpg")
      end
    end

    it "applies a host without a prefix" do
      with_root do |root|
        storage = file_system_storage(root)
        storage.write_file(fakeio, "foo.jpg")

        storage.url_of_file_at("foo.jpg", host: "http://124.83.12.24").should eq("http://124.83.12.24#{root}/foo.jpg")
      end
    end

    it "returns the path relative to the prefix" do
      with_root do |root|
        storage = file_system_storage(root, subdirectory: "prefix")
        storage.write_file(fakeio, "foo.jpg")

        storage.url_of_file_at("foo.jpg").should eq("/prefix/foo.jpg")
      end
    end

    it "percent-encodes each segment, so a browser cannot turn %2e%2e into .." do
      with_root do |root|
        storage = file_system_storage(root, subdirectory: "cache")

        storage.url_of_file_at("%2e%2e/store/victim.jpg").should eq("/cache/%252e%252e/store/victim.jpg")
        storage.url_of_file_at("a b.jpg").should eq("/cache/a%20b.jpg")
      end
    end

    it "accepts a host with a prefix" do
      with_root do |root|
        storage = file_system_storage(root, subdirectory: "prefix")
        storage.write_file(fakeio, "foo.jpg")

        storage.url_of_file_at("foo.jpg", host: "http://abc123.cloudfront.net").should eq("http://abc123.cloudfront.net/prefix/foo.jpg")
      end
    end
  end

  {"link", "alias/kept"}.each do |location|
    {"absolute_path_of_file_at", "url_of_file_at", "does_file_exist_at?", "open_file_for_reading", "write_file", "delete_file_at"}.each do |operation|
      it "refuses an internal symlink at #{location} for #{operation}" do
        with_root do |root|
          storage = file_system_storage(root)
          storage.write_file(fakeio("original"), "real/kept")
          target = File.join(root, "real/kept")
          File.symlink(target, File.join(root, "link"))
          File.symlink(File.join(root, "real"), File.join(root, "alias"))
          expect_raises(Gemma::InvalidStorageLocationError, "location #{location.inspect} contains a symlink") do
            case operation
            when "absolute_path_of_file_at" then storage.absolute_path_of_file_at(location)
            when "url_of_file_at"           then storage.url_of_file_at(location)
            when "does_file_exist_at?"      then storage.does_file_exist_at?(location)
            when "open_file_for_reading"    then storage.open_file_for_reading(location).close
            when "write_file"               then storage.write_file(fakeio("new"), location)
            when "delete_file_at"           then storage.delete_file_at(location)
            else                                 fail("unknown operation")
            end
          end
          File.read(target).should eq("original")
        end
      end
    end
  end

  it "refuses an internal link before creating a new folder" do
    with_root do |root|
      storage = file_system_storage(root)
      File.symlink(root, File.join(root, "alias"))
      expect_raises(Gemma::InvalidStorageLocationError, %(location "alias/new/file" contains a symlink)) do
        storage.write_file(fakeio, "alias/new/file")
      end
      Dir.exists?(File.join(root, "new")).should be_false
    end
  end

  it "keeps internal links during expiration and counts the real file once" do
    with_root do |root|
      storage = file_system_storage(root)
      storage.write_file(fakeio, "kept")
      link = File.join(root, "alias")
      File.symlink(File.join(root, "kept"), link)
      storage.delete_files_modified_before(Time.utc + 1.second).should eq(1_u64)
      File.symlink?(link).should be_true
    end
  end

  describe "#absolute_path_of_file_at" do
    context "at the boundary of the configured subdirectory" do
      it "resolves a file directly inside a real directory" do
        with_root do |root|
          storage = file_system_storage(root, subdirectory: "cache")
          storage.absolute_path_of_file_at("item").should eq(File.join(root, "cache/item"))
        end
      end
    end

    context "just past the boundary of the configured subdirectory" do
      it "refuses a replaced parent even when the final directory is real" do
        with_root do |root|
          storage = file_system_storage(root, subdirectory: "cache/files")
          File.rename(File.join(root, "cache"), File.join(root, "real"))
          File.symlink(File.join(root, "real"), File.join(root, "cache"))
          expect_raises(Gemma::InvalidStorageLocationError, %(location "item": the storage subdirectory contains a symlink)) do
            storage.absolute_path_of_file_at("item")
          end
        end
      end
    end
    it "returns the path to the file" do
      with_root do |root|
        file_system_storage(root).absolute_path_of_file_at("foo/bar/baz").should eq("#{root}/foo/bar/baz")
      end
    end

    it "refuses an id that reaches outside through a symlinked directory" do
      with_root do |root|
        outside = temporary_root
        Dir.mkdir_p(outside)
        File.write(File.join(outside, "secret.txt"), "secret")
        begin
          storage = file_system_storage(root, subdirectory: "cache")
          File.symlink(outside, File.join(storage.absolute_storage_directory, "link"))

          expect_raises(Gemma::InvalidStorageLocationError, %(location "link/secret.txt" contains a symlink)) { storage.open_file_for_reading("link/secret.txt") }
          expect_raises(Gemma::InvalidStorageLocationError, %(location "link/planted.txt" contains a symlink)) { storage.write_file(fakeio("pwn"), "link/planted.txt") }
          expect_raises(Gemma::InvalidStorageLocationError, %(location "link/secret.txt" contains a symlink)) { storage.delete_file_at("link/secret.txt") }
          File.exists?(File.join(outside, "planted.txt")).should be_false
          File.exists?(File.join(outside, "secret.txt")).should be_true
        ensure
          FileUtils.rm_rf(outside)
        end
      end
    end

    it "refuses a symlinked file that points outside" do
      with_root do |root|
        storage = file_system_storage(root)
        File.symlink("/etc/hosts", File.join(storage.absolute_storage_directory, "hosts"))

        expect_raises(Gemma::InvalidStorageLocationError, %(location "hosts" contains a symlink)) { storage.open_file_for_reading("hosts") }
      end
    end

    it "keeps a path that goes up and back down inside the directory" do
      with_root do |root|
        file_system_storage(root).absolute_path_of_file_at("a/../b.txt").should eq("#{root}/b.txt")
      end
    end

    {"../outside.txt", "a/../../outside.txt", "/etc/hosts", "", ".", "a/\0b"}.each do |escaping_id|
      it "raises Gemma::InvalidStorageLocationError for #{escaping_id.inspect}" do
        with_root do |root|
          message = if escaping_id.empty? || escaping_id.starts_with?('/') || escaping_id.includes?('\0')
                      "location #{escaping_id.inspect} is not a relative path"
                    else
                      "location #{escaping_id.inspect} resolves outside the storage directory"
                    end
          expect_raises(Gemma::InvalidStorageLocationError, message) { file_system_storage(root).absolute_path_of_file_at(escaping_id) }
        end
      end
    end
  end

  describe "#delete_file_at" do
    it "deletes the file and the directories it leaves empty, but never the storage directory" do
      with_root do |root|
        storage = file_system_storage(root, subdirectory: "store")
        storage.write_file(fakeio, "a/b/file.txt")

        storage.delete_file_at("a/b/file.txt")

        storage.does_file_exist_at?("a/b/file.txt").should be_false
        Dir.exists?(File.join(storage.absolute_storage_directory, "a")).should be_false
        Dir.exists?(storage.absolute_storage_directory).should be_true
      end
    end

    it "keeps a directory that still holds other files" do
      with_root do |root|
        storage = file_system_storage(root)
        storage.write_file(fakeio, "a/one.txt")
        storage.write_file(fakeio, "a/two.txt")

        storage.delete_file_at("a/one.txt")

        storage.does_file_exist_at?("a/two.txt").should be_true
      end
    end

    it "does nothing for a missing file" do
      with_root do |root|
        file_system_storage(root).delete_file_at("missing.txt")
      end
    end
  end
end
