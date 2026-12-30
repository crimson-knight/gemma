require "../../spec_helper"

describe Gemma::Storage::Memory do
  describe "#contents_by_storage_location" do
    it "returns copies, so changing one never changes the stored content" do
      storage = Gemma::Storage::Memory.new
      storage.write_file(IO::Memory.new("original"), "file.txt")

      snapshot = storage.contents_by_storage_location
      snapshot["file.txt"][0] = 'X'.ord.to_u8

      storage.open_file_for_reading("file.txt").gets_to_end.should eq("original")
    end
  end
end
