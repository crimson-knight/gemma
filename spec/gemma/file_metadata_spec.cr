require "../spec_helper"

# A row as Gemma 0.6 wrote it: `MetadataType` was a union hash, so numbers
# could be stored as JSON numbers or strings, and missing fields as null.
GEMMA_06_ROW = <<-JSON
  {"id":"9f2c4e1ab3d84f6e8a7b0c1d2e3f4a5b.png","storage_key":"store",
   "metadata":{"filename":"avatar.png","size":753,"mime_type":"image/png",
               "width":300,"height":"300","camera":"x100","rating":5,"blank":null}}
  JSON

describe Gemma::FileMetadata do
  it "loads a row written by Gemma 0.6" do
    file = Gemma::StoredFile.from_json(GEMMA_06_ROW)

    file.storage_location.should eq("9f2c4e1ab3d84f6e8a7b0c1d2e3f4a5b.png")
    file.storage_name.should eq("permanent")
    file.original_filename.should eq("avatar.png")
    file.size_in_bytes.should eq(753_i64)
    file.mime_type.should eq("image/png")
    file.dimensions_in_pixels.should eq({300, 300})
    file.metadata.custom_metadata.should eq({"camera" => "x100", "rating" => "5"})
  end

  it "writes the 0.6 row back with typed numbers and the same keys" do
    reloaded = JSON.parse(Gemma::StoredFile.from_json(GEMMA_06_ROW).to_json)

    reloaded["metadata"].as_h.keys.sort!.should eq(["camera", "filename", "height", "mime_type", "rating", "size", "width"])
    reloaded["metadata"]["height"].as_i.should eq(300)
    Gemma::StoredFile.from_json(reloaded.to_json).metadata.should eq(Gemma::StoredFile.from_json(GEMMA_06_ROW).metadata)
  end

  it "loads a custom number past Int64, which Gemma 0.6 stored as UInt64" do
    file = Gemma::StoredFile.from_json(%({"id":"a","storage_key":"store","metadata":{"counter":18446744073709551615,"ratio":0.5}}))

    file.metadata.custom_metadata.should eq({"counter" => "18446744073709551615", "ratio" => "0.5"})
  end

  it "round trips the full unsigned size range and refuses out-of-range values" do
    file = Gemma::StoredFile.from_json(%({"id":"a","storage_key":"store","metadata":{"size":18446744073709551615}}))
    file.size_in_bytes.should eq(UInt64::MAX)
    Gemma::StoredFile.from_json(file.to_json).size_in_bytes.should eq(UInt64::MAX)
    Gemma::FileMetadata.from_json(%({"size":"18446744073709551616"})).size_in_bytes.should be_nil
    Gemma::FileMetadata.from_json(%({"size":-1})).size_in_bytes.should be_nil
    Gemma::FileMetadata.from_json(%({"size":0})).size_in_bytes.should eq(0_u64)
  end

  it "keeps the full unsigned pixel range and rejects values outside it" do
    metadata = Gemma::FileMetadata.from_json(%({"width":4294967295,"height":0}))
    metadata.dimensions_in_pixels.should eq({UInt32::MAX, 0_u32})
    invalid = Gemma::FileMetadata.from_json(%({"width":4294967296,"height":-1}))
    invalid.width_in_pixels.should be_nil
    invalid.height_in_pixels.should be_nil
  end

  it "rejects negative signed sizes and dimensions by field" do
    expect_raises(ArgumentError, "size_in_bytes must be nonnegative") { Gemma::FileMetadata.new(size_in_bytes: -1_i64) }
    expect_raises(ArgumentError, "width_in_pixels must be nonnegative") { Gemma::FileMetadata.new(width_in_pixels: -1) }
    expect_raises(ArgumentError, "height_in_pixels must be nonnegative") { Gemma::FileMetadata.new(height_in_pixels: -1) }
    Gemma::FileMetadata.new(size_in_bytes: 0_i64, width_in_pixels: Int32::MAX, height_in_pixels: 0).dimensions_in_pixels.should eq({Int32::MAX.to_u32, 0_u32})
    Gemma::FileMetadata.new(size_in_bytes: UInt64::MAX, width_in_pixels: UInt32::MAX, height_in_pixels: 0_u32).size_in_bytes.should eq(UInt64::MAX)
  end

  it "loads a row with a string size" do
    Gemma::StoredFile.from_json(%({"id":"a","storage_key":"store","metadata":{"size":"50"}})).size_in_bytes.should eq(50_i64)
  end

  it "loads a row without metadata" do
    Gemma::StoredFile.from_json(%({"id":"a","storage_key":"store"})).metadata.should eq(Gemma::FileMetadata.new)
  end

  it "skips nested values, which Gemma never writes" do
    metadata = Gemma::FileMetadata.from_json(%({"size":1,"nested":{"a":1},"list":[1]}))

    metadata.size_in_bytes.should eq(1_i64)
    metadata.custom_metadata.should be_empty
  end

  it "never writes an extra key over a built-in field" do
    metadata = Gemma::FileMetadata.new(size_in_bytes: 5_i64)
    metadata.custom_metadata["size"] = "999"

    JSON.parse(metadata.to_json)["size"].as_i.should eq(5)
  end
end
