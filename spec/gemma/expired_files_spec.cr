require "../spec_helper"

describe Gemma do
  describe ".delete_temporary_files_older_than" do
    before_each { reset_storages }
    after_each { reset_storages }

    it "cleans only old temporary writes and counts a location once" do
      storage = memory_storage("temporary")
      storage.write_file(fakeio, "old")
      written = Time.utc
      while Time.utc <= written
        Fiber.yield
      end
      cutoff = Time.utc
      storage.write_file(fakeio, "new")
      written = Time.utc
      while Time.utc <= written
        Fiber.yield
      end
      storage.delete_files_modified_before(cutoff).should eq(1_u64)
      storage.contents_by_storage_location.keys.should eq(["new"])
      kept = Gemma.upload_to_permanent_storage(fakeio)
      Gemma.delete_temporary_files_older_than(1.day).should eq(0_u64)
      Gemma.delete_temporary_files_older_than(0.seconds).should eq(1_u64)
      Gemma.delete_temporary_files_older_than(0.seconds).should eq(0_u64)
      kept.exists_in_storage?.should be_true
      expect_raises(ArgumentError, "age must be nonnegative") { Gemma.delete_temporary_files_older_than(-1.second) }
    end

    it "keeps the cutoff itself, file and directory links, and their targets" do
      with_file_system_storages do |root|
        folder = File.join(root, "temporary")
        outside = File.join(root, "permanent", "kept")
        old = File.join(folder, "sub", "old")
        exact = File.join(folder, "exact")
        cutoff = Time.utc(2025, 12, 1)
        Dir.mkdir_p(File.dirname(old))
        File.touch(old, cutoff - 1.second)
        File.touch(exact, cutoff)
        File.touch(outside, cutoff - 1.day)
        File.symlink(outside, File.join(folder, "link"))
        File.symlink(File.dirname(outside), File.join(folder, "directory"))
        Gemma.find_storage_named("temporary").delete_files_modified_before(cutoff).should eq(1_u64)
        File.exists?(old).should be_false
        File.exists?(exact).should be_true
        Gemma.delete_temporary_files_older_than(1.day).should eq(1_u64)
        File.symlink?(File.join(folder, "link")).should be_true
        File.symlink?(File.join(folder, "directory")).should be_true
        File.exists?(outside).should be_true
      end
    end

    it "names the temporary adapter that cannot expire files" do
      client = Gemma::Storage::S3::Client.new("us-east-2", "test", "test")
      Gemma.configure(&.temporary_storage=(Gemma::Storage::S3.new("test", client)))
      expect_raises(Gemma::Error, "temporary storage Gemma::Storage::S3 does not support deleting files by age") do
        Gemma.delete_temporary_files_older_than(1.day)
      end
    end
  end
end
