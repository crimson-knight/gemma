require "../spec_helper"

describe Gemma::TemporaryFileReference do
  describe ".is_valid_storage_location?" do
    {"5127d51a19fb01bcb0c5b407d418abfc", "5127d51a19fb01bcb0c5b407d418abfc.jpg", "test/abc.pdf", "a_b-c.d"}.each do |generated_id|
      it "accepts #{generated_id.inspect}" do
        Gemma::TemporaryFileReference.is_valid_storage_location?(generated_id).should be_true
      end
    end

    {"", "../etc/hosts", "a/../b", "/etc/hosts", ".hidden", "a//b", "a/./b", "with space", "a\\b", "x" * 1025}.each do |hostile_id|
      it "rejects #{hostile_id.inspect[0, 40]}" do
        Gemma::TemporaryFileReference.is_valid_storage_location?(hostile_id).should be_false
      end
    end
  end

  describe ".parse_untrusted_json" do
    it "reads the id, the storage key and the client's filename" do
      reference = Gemma::TemporaryFileReference.parse_untrusted_json(%({"id":"abc","storage_key":"temporary","metadata":{"filename":"a.png","size":1}}))

      reference.storage_location.should eq("abc")
      reference.storage_name.should eq("temporary")
      reference.metadata.original_filename.should eq("a.png")
    end

    it "accepts a reference without metadata" do
      Gemma::TemporaryFileReference.parse_untrusted_json(%({"id":"abc","storage_key":"temporary"})).metadata.original_filename.should be_nil
    end

    {
      "id"                => %({"id":1,"storage_key":"temporary","metadata":{"filename":"a.png"}}),
      "storage_key"       => %({"id":"abc","storage_key":1,"metadata":{"filename":"a.png"}}),
      "metadata"          => %({"id":"abc","storage_key":"temporary","metadata":[]}),
      "metadata.filename" => %({"id":"abc","storage_key":"temporary","metadata":{"filename":[]}}),
    }.each do |field, json|
      it "rejects an invalid #{field} alone" do
        expect_raises(Gemma::FileNotInTemporaryStorageError, "expected a cached file reference") do
          Gemma::TemporaryFileReference.parse_untrusted_json(json)
        end
      end
    end

    it "raises Gemma::FileNotInTemporaryStorageError for JSON that is not a reference" do
      expect_raises(Gemma::FileNotInTemporaryStorageError, "expected a cached file reference") { Gemma::TemporaryFileReference.parse_untrusted_json(%({"storage_key":"temporary"})) }
      expect_raises(Gemma::FileNotInTemporaryStorageError, "expected a cached file reference") { Gemma::TemporaryFileReference.parse_untrusted_json("not json") }
    end
  end
end

describe "Gemma::FileAttachment#attach_temporary_file_from_reference with a cached file reference" do
  before_each { reset_storages }

  it "attaches a file the cache holds, with metadata read from the stored bytes" do
    cached = Gemma.upload_to_storage_named("temporary", fakeio("cached bytes"))
    attacher = Gemma::FileAttachment.new

    attacher.attach_temporary_file_from_reference(%({"id":"#{cached.storage_location}","storage_key":"temporary","metadata":{"filename":"report.pdf","size":999}}))

    attached = attacher.attached_file || fail("expected an attached file")
    attached.storage_location.should eq(cached.storage_location)
    attached.storage_name.should eq("temporary")
    attached.size_in_bytes.should eq("cached bytes".bytesize)
    attached.original_filename.should eq("report.pdf")
    attacher.has_attached_file_changed?.should be_true
  end

  it "accepts the same reference as a Hash" do
    cached = Gemma.upload_to_storage_named("temporary", fakeio("cached bytes"))
    attacher = Gemma::FileAttachment.new

    reference = {"id" => cached.storage_location, "storage_key" => "temporary"}
    attacher.attach_temporary_file_from_reference(reference)

    attacher.attached_file.try(&.storage_location).should eq(cached.storage_location)
  end

  it "checks a deserialized StoredFile like a client reference" do
    stored = Gemma.upload_to_storage_named("permanent", fakeio)
    forged = Gemma::StoredFile.from_json(%({"id":"#{stored.storage_location}","storage_key":"permanent","metadata":{}}))

    expect_raises(Gemma::FileNotInTemporaryStorageError, %(expected a file in the "temporary" storage, got "permanent")) { Gemma::FileAttachment.new.attach_temporary_file_from_reference(forged) }
  end

  it "re-reads the metadata of a cached StoredFile instead of trusting it" do
    cached = Gemma.upload_to_storage_named("temporary", fakeio("cached bytes"))
    forged = Gemma::StoredFile.from_json(%({"id":"#{cached.storage_location}","storage_key":"temporary","metadata":{"size":1}}))
    attacher = Gemma::FileAttachment.new

    attacher.attach_temporary_file_from_reference(forged)

    attacher.attached_file.try(&.size_in_bytes).should eq("cached bytes".bytesize)
  end

  it "refuses a file in permanent storage" do
    stored = Gemma.upload_to_storage_named("permanent", fakeio)

    expect_raises(Gemma::FileNotInTemporaryStorageError, %(expected a file in the "temporary" storage, got "permanent")) do
      Gemma::FileAttachment.new.attach_temporary_file_from_reference(%({"id":"#{stored.storage_location}","storage_key":"permanent"}))
    end
  end

  it "refuses an id the cache does not hold" do
    expect_raises(Gemma::FileNotInTemporaryStorageError, %(no cached file "0123456789abcdef0123456789abcdef")) do
      Gemma::FileAttachment.new.attach_temporary_file_from_reference(%({"id":"0123456789abcdef0123456789abcdef","storage_key":"temporary"}))
    end
  end

  it "refuses an id that is not a generated location" do
    expect_raises(Gemma::InvalidStorageLocationError, %("../secrets.txt" is not a location Gemma generates)) do
      Gemma::FileAttachment.new.attach_temporary_file_from_reference(%({"id":"../secrets.txt","storage_key":"temporary"}))
    end
  end
end

describe "Gemma.upload_to_storage_named" do
  before_each { reset_storages }

  it "generates a 32-character hex location from a secure source" do
    uploader.upload_file(fakeio("\u0000")).storage_location.should match(/\A[0-9a-f]{32}\z/)
  end

  it "keeps the client's extension, lowercased, when it fits the detected type" do
    uploader.upload_file(image("320x180.jpg"), original_filename: "photo.JPG").storage_location.should match(/\A[0-9a-f]{32}\.jpg\z/)
  end

  it "streams an StoredFile from another storage" do
    cached = Gemma.upload_to_storage_named("temporary", fakeio("cached bytes"))

    stored = Gemma.upload_to_storage_named("permanent", cached)

    stored.storage_name.should eq("permanent")
    stored.open_for_reading(&.gets_to_end).should eq("cached bytes")
    cached.exists_in_storage?.should be_true
  end
end
