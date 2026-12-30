require "../grant_helper"

describe "Gemma storage names" do
  before_each { reset_storages }

  it "writes the two canonical names and keeps the wire keys" do
    first = Gemma.upload_to_temporary_storage(fakeio("a"))
    second = Gemma.upload_to_permanent_storage(fakeio("b"))
    first.to_json.should contain(%("storage_key":"temporary"))
    second.to_json.should contain(%("storage_key":"permanent"))
    second.to_json.should contain(%("id":"#{second.storage_location}"))
    first.storage_holding_this_file.should be(Gemma.settings.temporary_storage)
    second.storage_holding_this_file.should be(Gemma.settings.permanent_storage)
  end

  it "uses the registered adapter for another storage name" do
    archive = Gemma::Storage::Memory.new
    Gemma.settings.register_additional_storage_named("archive", archive)
    stored = Gemma.upload_to_storage_named("archive", fakeio("a"))
    stored.storage_name.should eq("archive")
    archive.open_file_for_reading(stored.storage_location).gets_to_end.should eq("a")
  end

  {"temporary", "permanent", "cache", "store"}.each do |reserved_name|
    it "explains why #{reserved_name} is reserved and preserves its adapter" do
      original = Gemma.find_storage_named(reserved_name)
      message = "Storage name #{reserved_name.inspect} is reserved for temporary_storage or permanent_storage"
      error = expect_raises(ArgumentError, message) do
        Gemma.settings.register_additional_storage_named(reserved_name, Gemma::Storage::Memory.new)
      end
      error.message.should eq(message)
      Gemma.find_storage_named(reserved_name).should be(original)
    end
  end

  {"cache" => "temporary", "store" => "permanent", "archive" => "archive"}.each do |old_name, canonical_name|
    it "loads #{old_name} in a single JSON object and a list" do
      json = %({"storage_key":"#{old_name}","id":"one"})
      Gemma.load_stored_file_from_trusted_json(json).storage_name.should eq(canonical_name)
      Array(Gemma::StoredFile).from_json("[#{json}]").map(&.storage_name).should eq([canonical_name])
      Gemma::TemporaryFileReference.parse_untrusted_json(json).storage_name.should eq(canonical_name)
    end

    it "loads #{old_name} in a single YAML document and a list" do
      yaml = "storage_key: #{old_name}\nid: one\n"
      Gemma::StoredFile.from_yaml(yaml).storage_name.should eq(canonical_name)
      list = Array(Gemma::StoredFile).from_yaml("- storage_key: #{old_name}\n  id: one\n")
      list.map(&.storage_name).should eq([canonical_name])
    end
  end

  it "preserves both raw columns across a title change and rewrites only a replaced list" do
    photo_json = %({ "storage_key": "store", "id": "picture", "metadata": {"mime_type":"image/png"} })
    documents_json = %([ { "storage_key": "store", "id": "first" }, {"id":"second", "storage_key":"cache"} ])
    listing = IntegrationListing.new(title: "first")
    listing.save!
    IntegrationListing.adapter.open do |database|
      database.exec("UPDATE integration_listings SET photo_data = ?, documents_data = ? WHERE id = ?", photo_json, documents_json, listing.id)
    end
    loaded = IntegrationListing.find!(listing.id)
    loaded.photo.try(&.storage_name).should eq("permanent")
    loaded.list_of_documents.map(&.storage_name).should eq(["permanent", "temporary"])
    loaded.title = "second"
    loaded.save!
    IntegrationListing.adapter.open do |database|
      database.query_one("SELECT title, photo_data, documents_data FROM integration_listings WHERE id = ?", listing.id, as: {String, String, String}).should eq({"second", photo_json, documents_json})
    end
    loaded.list_of_documents = [fakeio("changed")]
    loaded.save!
    IntegrationListing.adapter.open do |database|
      picture, documents = database.query_one("SELECT photo_data, documents_data FROM integration_listings WHERE id = ?", listing.id, as: {String, String})
      picture.should eq(photo_json)
      documents.should contain(%("storage_key":"permanent"))
      documents.should_not contain("second")
    end
  end

  it "removes the photo explicitly and deletes the file only after save" do
    listing = IntegrationListing.new
    listing.photo = IO::Memory.new(fixture_bytes("small.png"))
    listing.save!
    photo = listing.photo || fail("missing saved photo")
    listing.remove_photo
    listing.photo.should be_nil
    listing.has_photo_changed?.should be_true
    photo.exists_in_storage?.should be_true
    listing.save!
    photo.exists_in_storage?.should be_false
    IntegrationListing.find!(listing.id).photo.should be_nil
  end
end
