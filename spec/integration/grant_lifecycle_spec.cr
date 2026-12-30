require "../grant_helper"

# The shape of `Amber::Router::File`.
private record LifecyclePart, file : File, filename : String?, headers : HTTP::Headers

# A Memory storage, seeded from *source*, whose delete of one id raises.
private class FailingDeleteMemoryStorage < Gemma::Storage::Memory
  def initialize(source : Gemma::Storage::Memory, @failing_id : String)
    super()
    source.contents_by_storage_location.each { |id, content| write_file(IO::Memory.new(content), id) }
  end

  def delete_file_at(storage_location : String) : Nil
    raise IO::Error.new("delete refused for #{storage_location}") if storage_location == @failing_id
    super
  end
end

private def stored_ids : Array(String)
  memory_storage("permanent").contents_by_storage_location.keys.sort!
end

private def png_io : IO
  IO::Memory.new(File.read(File.join(SPEC_SUPPORT_DIRECTORY, "300x300.png")).to_slice)
end

private def saved_listing : IntegrationListing
  listing = IntegrationListing.new(title: "first")
  listing.photo = png_io
  listing.floor_plan = IO::Memory.new("plan")
  listing.list_of_documents = [IO::Memory.new("one"), IO::Memory.new("two")]
  listing.save || raise "setup: save failed: #{listing.errors.map(&.to_s)}"
  listing
end

describe "Gemma::Grant attachment lifecycle on a real Grant model" do
  before_each { reset_storages }

  it "saves, reloads and reads back the stored file" do
    user = IntegrationUser.new
    user.avatar = IO::Memory.new("avatar bytes")
    user.save.should be_true

    reloaded = IntegrationUser.find!(user.id)
    avatar = reloaded.avatar || fail("expected the reloaded avatar")
    avatar.storage_name.should eq("permanent")
    avatar.open_for_reading(&.gets_to_end).should eq("avatar bytes")
    avatar.size_in_bytes.should eq("avatar bytes".bytesize)
  end

  describe "a model with two has_one_attached_file and one has_many_attached_files" do
    it "stores all three, each with its own uploader, and reloads them" do
      listing = saved_listing

      reloaded = IntegrationListing.find!(listing.id)
      reloaded.photo.try(&.mime_type).should eq("image/png")
      reloaded.floor_plan.try(&.storage_location).to_s.should start_with("test/")
      reloaded.list_of_documents.map(&.open_for_reading(&.gets_to_end)).should eq(["one", "two"])
      memory_storage("temporary").contents_by_storage_location.should be_empty
      stored_ids.size.should eq(4)
    end

    it "names the list helpers with name_of_one_file:" do
      listing = saved_listing
      listing.add_document_file(IO::Memory.new("three"))
      listing.save.should be_true

      IntegrationListing.find!(listing.id).list_of_documents.size.should eq(3)
    end
  end

  describe "a save that fails after the write" do
    it "deletes the promoted file and keeps the stored one when after_save raises" do
      listing = saved_listing
      old_photo = listing.photo || fail("expected a photo")
      before = stored_ids

      listing.photo = png_io
      listing.fail_after_save = true
      expect_raises(IO::Error, "after_save failed") { listing.save }

      stored_ids.should eq(before)
      old_photo.exists_in_storage?.should be_true
      IntegrationListing.find!(listing.id).photo.should eq(old_photo)
    end

    it "promotes again when saved after the failure" do
      listing = saved_listing
      old_photo = listing.photo || fail("expected a photo")
      listing.photo = png_io
      listing.fail_after_save = true
      expect_raises(IO::Error, "after_save failed") { listing.save }

      listing.fail_after_save = false
      listing.save.should be_true

      new_photo = IntegrationListing.find!(listing.id).photo || fail("expected a photo")
      new_photo.should_not eq(old_photo)
      new_photo.exists_in_storage?.should be_true
      old_photo.exists_in_storage?.should be_false
    end

    it "deletes the promoted file when an enclosing transaction rolls back" do
      listing = saved_listing
      old_photo = listing.photo || fail("expected a photo")
      before = stored_ids

      IntegrationListing.transaction do
        listing.photo = png_io
        listing.save.should be_true
        raise Grant::Transaction::Rollback.new
      end

      stored_ids.should eq(before)
      old_photo.exists_in_storage?.should be_true
    end
  end

  describe "destroy" do
    it "keeps every file when the destroy rolls back" do
      listing = saved_listing
      before = stored_ids

      IntegrationListing.transaction do
        listing.destroy
        raise Grant::Transaction::Rollback.new
      end

      stored_ids.should eq(before)
    end

    it "deletes every stored file once the destroy commits" do
      listing = saved_listing
      listing.destroy.should be_true

      stored_ids.should be_empty
    end
  end

  describe "deferred removal" do
    it "deletes nothing on remove_ or clear_ without a save" do
      listing = saved_listing
      before = stored_ids
      first_document = listing.list_of_documents.first

      listing.remove_document_file(first_document)
      listing.list_of_documents.size.should eq(1)
      stored_ids.should eq(before)

      listing.remove_all_documents
      listing.photo = nil
      stored_ids.should eq(before)
    end

    it "deletes the removed files after the save commits" do
      listing = saved_listing
      first_document = listing.list_of_documents.first

      listing.remove_document_file(first_document)
      listing.save.should be_true

      first_document.exists_in_storage?.should be_false
      IntegrationListing.find!(listing.id).list_of_documents.size.should eq(1)
    end
  end

  it "takes the client's filename and type claim from an Amber multipart part" do
    part = LifecyclePart.new(tempfile("plan", "upload"), "../floor plan.txt", HTTP::Headers{"Content-Type" => "text/plain"})
    listing = IntegrationListing.new
    listing.floor_plan = part
    listing.save.should be_true

    plan = IntegrationListing.find!(listing.id).floor_plan || fail("expected a floor plan")
    plan.original_filename.should eq("floor plan.txt")
    plan.metadata.custom_metadata["declared_content_type"].should eq("text/plain")
  end

  describe "a client's cached-file reference" do
    it "attaches a file the cache holds, with metadata read from its bytes" do
      cached = Gemma.upload_to_storage_named("temporary", png_io)
      listing = IntegrationListing.new
      listing.photo = Gemma::TemporaryFileReference.parse_untrusted_json(%({"id":"#{cached.storage_location}","storage_key":"temporary","metadata":{"filename":"me.png","size":1,"mime_type":"text/html"}}))
      listing.save.should be_true

      photo = listing.photo || fail("expected a photo")
      photo.mime_type.should eq("image/png")
      photo.size_in_bytes.should eq(cached.size_in_bytes)
      photo.original_filename.should eq("me.png")
    end

    it "refuses a traversal id" do
      listing = IntegrationListing.new

      expect_raises(Gemma::InvalidStorageLocationError, %("../store/x.png" is not a location Gemma generates)) do
        listing.photo = Gemma::TemporaryFileReference.new("../store/x.png", "temporary")
      end
    end

    it "refuses a file on another storage" do
      stored = Gemma.upload_to_storage_named("permanent", png_io)
      listing = IntegrationListing.new

      expect_raises(Gemma::FileNotInTemporaryStorageError, %(expected a file in the "temporary" storage, got "permanent")) do
        listing.photo = Gemma::TemporaryFileReference.new(stored.storage_location, "permanent")
      end
    end
  end

  describe "validators" do
    it "rejects a text file when only images are accepted" do
      listing = IntegrationListing.new
      listing.photo = IO::Memory.new("plain text")

      listing.save.should be_false
      listing.errors.map(&.to_s).should eq(["Photo has an invalid content type"])
      stored_ids.should be_empty
    end

    it "fails a size rule when the size is unknown, as in a row without one" do
      IntegrationProfile.adapter.open do |database|
        database.exec %(INSERT INTO integration_profiles (id, avatar_data) VALUES (77, '{"id":"old.png","storage_key":"permanent","metadata":{"filename":"old.png"}}'))
      end
      profile = IntegrationProfile.find!(77)

      profile.avatar.try(&.size_in_bytes).should be_nil
      profile.valid?.should be_false
      profile.errors.map(&.to_s).should eq(["Avatar is too large (maximum is 3 bytes)"])
    end

    it "limits the number of files in a list" do
      listing = IntegrationListing.new
      listing.list_of_documents = (1..4).map { |number| IO::Memory.new("doc #{number}") }

      listing.valid?.should be_false
      listing.errors.map(&.to_s).should eq(["Documents has too many files (maximum is 3)"])
    end
  end

  describe "several saves in one transaction" do
    it "promotes each save's file and keeps only the last one at commit" do
      listing = saved_listing
      first_photo = listing.photo || fail("expected a photo")
      second_photo = nil

      IntegrationListing.transaction do
        listing.photo = png_io
        listing.save.should be_true
        second_photo = listing.photo
        listing.photo = png_io
        listing.save.should be_true
      end

      final = IntegrationListing.find!(listing.id).photo || fail("expected a photo")
      final.storage_name.should eq("permanent")
      final.exists_in_storage?.should be_true
      first_photo.exists_in_storage?.should be_false
      second_photo.try(&.exists_in_storage?).should be_false
      memory_storage("temporary").contents_by_storage_location.should be_empty
    end

    it "undoes only the save inside a rolled-back savepoint" do
      listing = saved_listing
      kept_photo = nil
      discarded_photo = nil

      IntegrationListing.transaction do
        listing.photo = png_io
        listing.save.should be_true
        kept_photo = listing.photo

        IntegrationListing.transaction(requires_new: true) do
          listing.photo = png_io
          listing.save.should be_true
          discarded_photo = listing.photo
          raise Grant::Transaction::Rollback.new
        end
      end

      kept_photo.try(&.exists_in_storage?).should be_true
      discarded_photo.try(&.exists_in_storage?).should be_false
      IntegrationListing.find!(listing.id).photo.should eq(kept_photo)
    end

    it "restores the committed file when two saves of one record roll back together" do
      listing = saved_listing
      committed_photo = listing.photo

      IntegrationListing.transaction do
        listing.photo = png_io
        listing.save.should be_true
        listing.photo = png_io
        listing.save.should be_true
        raise Grant::Transaction::Rollback.new
      end

      listing.photo_data.should eq(committed_photo)
      committed_photo.try(&.exists_in_storage?).should be_true
      IntegrationListing.find!(listing.id).photo.should eq(committed_photo)
    end

    it "writes a rolled-back removal again on the next save" do
      listing = saved_listing
      committed_photo = listing.photo

      IntegrationListing.transaction do
        listing.photo = nil
        listing.save.should be_true
        raise Grant::Transaction::Rollback.new
      end

      listing.has_photo_changed?.should be_true
      listing.save.should be_true
      IntegrationListing.find!(listing.id).photo.should be_nil
      committed_photo.try(&.exists_in_storage?).should be_false
    end

    it "keeps the committed file when it is removed without a later save" do
      listing = saved_listing
      saved_photo = nil

      IntegrationListing.transaction do
        listing.photo = png_io
        listing.save.should be_true
        saved_photo = listing.photo
        listing.photo = nil
        listing.remove_all_documents
      end

      saved_photo.try(&.exists_in_storage?).should be_true
      IntegrationListing.find!(listing.id).list_of_documents.size.should eq(2)
      listing.has_photo_changed?.should be_true
    end

    it "deletes what an earlier save promoted when the record is destroyed in the same transaction" do
      listing = saved_listing

      IntegrationListing.transaction do
        listing.photo = png_io
        listing.save.should be_true
        listing.destroy.should be_true
      end

      stored_ids.should be_empty
      memory_storage("temporary").contents_by_storage_location.should be_empty
    end
  end

  describe "the column" do
    it "refuses a value set directly, which would skip the reference checks" do
      victim = saved_listing
      victim_photo = victim.photo || fail("expected a photo")

      rows_before = IntegrationListing.count
      thief = IntegrationListing.new
      thief.photo_data = Gemma::StoredFile.new(victim_photo.storage_location, "permanent", Gemma::FileMetadata.new(mime_type: "image/png"))

      thief.save.should be_false
      IntegrationListing.count.should eq(rows_before)
    end

    it "refuses a value set directly on a loaded record" do
      listing = IntegrationListing.find!(saved_listing.id)
      listing.photo_data = Gemma::StoredFile.new("other.png", "permanent")

      listing.save.should be_false
    end

    it "refuses a file pushed into the list column in place" do
      victim = saved_listing
      victim_document = victim.list_of_documents.first

      listing = IntegrationListing.find!(saved_listing.id)
      if list_column = listing.documents_data
        list_column << Gemma::StoredFile.new(victim_document.storage_location, "permanent")
      else
        fail("expected the documents column")
      end

      listing.save.should be_false
    end

    it "attaches a cached-file reference given as a nested hash" do
      cached = Gemma.upload_to_storage_named("temporary", png_io)
      listing = IntegrationListing.new
      listing.photo = {"id" => cached.storage_location, "storage_key" => "temporary", "metadata" => {"filename" => "me.png"}}
      listing.save.should be_true

      photo = listing.photo || fail("expected a photo")
      photo.mime_type.should eq("image/png")
      photo.original_filename.should eq("me.png")
    end

    it "round-trips through the model's JSON and YAML" do
      listing = IntegrationListing.find!(saved_listing.id)
      photo = listing.photo || fail("expected a photo")

      Gemma::StoredFile.from_yaml(photo.to_yaml).metadata.should eq(photo.metadata)
      IntegrationListing.from_yaml(listing.to_yaml).photo_data.try(&.metadata).should eq(photo.metadata)
      IntegrationListing.from_json(listing.to_json).documents_data.try(&.size).should eq(2)
    end
  end

  it "leaves the list unchanged when one replacement fails" do
    listing = saved_listing
    before = listing.list_of_documents

    expect_raises(Gemma::InvalidStorageLocationError, %("../x" is not a location Gemma generates)) do
      listing.list_of_documents = [IO::Memory.new("new"), Gemma::TemporaryFileReference.new("../x", "temporary")]
    end

    listing.list_of_documents.should eq(before)
    listing.have_documents_changed?.should be_false
    memory_storage("temporary").contents_by_storage_location.should be_empty
  end

  it "records the committed column and runs every delete when one delete after commit fails" do
    listing = saved_listing
    first_document, second_document = listing.list_of_documents
    listing.list_of_documents = [IO::Memory.new("three")]
    failing_store = FailingDeleteMemoryStorage.new(memory_storage("permanent"), first_document.storage_location)
    Gemma.configure(&.permanent_storage=(failing_store))

    listing.save.should be_true

    failing_store.contents_by_storage_location.has_key?(first_document.storage_location).should be_true
    failing_store.contents_by_storage_location.has_key?(second_document.storage_location).should be_false
    listing.title = "saved again"
    listing.save.should be_true
  end

  it "keeps a referenced cached file when a later replacement fails" do
    listing = saved_listing
    referenced = Gemma.upload_to_storage_named("temporary", IO::Memory.new("kept"))

    expect_raises(Gemma::InvalidStorageLocationError, %("../x" is not a location Gemma generates)) do
      listing.list_of_documents = [
        Gemma::TemporaryFileReference.new(referenced.storage_location, "temporary"),
        IO::Memory.new("new"),
        Gemma::TemporaryFileReference.new("../x", "temporary"),
      ]
    end

    memory_storage("temporary").contents_by_storage_location.keys.should eq([referenced.storage_location])
  end

  it "deletes what a save already promoted when a later promotion in the list fails" do
    listing = IntegrationListing.new(title: "promotion fails")
    listing.list_of_documents = [IO::Memory.new("one"), IO::Memory.new("two")]
    second_cached = listing.list_of_documents.last
    memory_storage("temporary").delete_file_at(second_cached.storage_location)

    expect_raises(Gemma::FileNotFoundInStorageError, "file #{second_cached.storage_location.inspect} not found on storage") do
      listing.save
    end

    stored_ids.should be_empty
  end

  describe "the file validators" do
    it "compile with the supported names without warnings" do
      result = SnippetCompiler.check <<-CRYSTAL
        require "gemma"
        require "grant"
        require "grant/adapter/sqlite/grant_engine"
        require "gemma/grant"
        Grant::Connections << Grant::Adapter::Sqlite.new(name: "sqlite", url: "sqlite3::memory:")

        class LegacyValidatedUser < Grant::Base
          include Gemma::Grant::ModelWithAttachedFiles
          include Gemma::Grant::AttachedFileValidationRules

          column id : Int64, primary: true
          has_one_attached_file :avatar

          validates_attached_file_size_of :avatar, maximum_size_in_bytes: 5
          validates_attached_file_type_of :avatar, list_of_accepted_mime_types: "image/png"
        end

        LegacyValidatedUser.new.valid?
        CRYSTAL

      result.exit_code.should eq(0)
    end
  end
end
