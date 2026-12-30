require "../grant_helper"

private def avatar_io : FakeIO
  fakeio("avatar content", filename: "avatar.jpg")
end

private def image_io(number : Int32) : FakeIO
  fakeio("image#{number} content", filename: "image#{number}.jpg")
end

private def saved_file(record_file : Gemma::StoredFile?) : Gemma::StoredFile
  record_file || fail("expected an attached file")
end

describe "Gemma::Grant::ModelWithAttachedFiles on a real Grant model" do
  before_each { reset_storages }

  it "uses Grant's own SQLite engine" do
    Grant.settings.sqlite_engine.should eq(:grant)
  end

  describe "has_one_attached_file" do
    it "accepts an IO object" do
      user = IntegrationUser.new(first_name: "John")
      user.avatar = avatar_io

      user.avatar.should_not be_nil
      user.has_avatar_changed?.should be_true
    end

    it "accepts nil to remove the attachment" do
      user = IntegrationUser.new
      user.avatar = avatar_io
      user.avatar = nil

      user.avatar.should be_nil
      user.has_avatar_changed?.should be_true
    end

    it "returns nil when nothing is attached" do
      IntegrationUser.new.avatar.should be_nil
    end

    it "returns the attached file with its metadata" do
      user = IntegrationUser.new
      user.avatar = avatar_io

      avatar = saved_file(user.avatar)
      avatar.should be_a(Gemma::StoredFile)
      avatar.original_filename.should eq("avatar.jpg")
    end

    it "returns a URL when a file is attached" do
      user = IntegrationUser.new
      user.avatar = avatar_io

      user.url_of_avatar.to_s.should start_with("memory://")
    end

    it "promotes the cached file on save" do
      user = IntegrationUser.new
      user.avatar = avatar_io
      saved_file(user.avatar).storage_name.should eq("temporary")

      user.save.should be_true

      saved_file(user.avatar).storage_name.should eq("permanent")
    end

    it "sets the column in memory and clears the changed flag after save" do
      user = IntegrationUser.new
      user.avatar = avatar_io
      user.save

      user.avatar_data.try(&.storage_name).should eq("permanent")
      user.has_avatar_changed?.should be_false
    end

    it "deletes the stored file when the record is destroyed" do
      user = IntegrationUser.new
      user.avatar = avatar_io
      user.save
      avatar = saved_file(user.avatar)
      avatar.exists_in_storage?.should be_true

      user.destroy

      avatar.exists_in_storage?.should be_false
    end
  end

  describe "has_many_attached_files" do
    it "accepts an array of IO objects" do
      post = IntegrationPost.new(title: "Test Post")
      post.list_of_images = [image_io(1), image_io(2)]

      post.list_of_images.size.should eq(2)
      post.have_images_changed?.should be_true
    end

    it "returns an empty array when nothing is attached" do
      IntegrationPost.new.list_of_images.should eq([] of Gemma::StoredFile)
    end

    it "returns the attached files" do
      post = IntegrationPost.new
      post.list_of_images = [image_io(1), image_io(2)]

      post.list_of_images.size.should eq(2)
      post.list_of_images.each(&.should(be_a(Gemma::StoredFile)))
    end

    it "adds a single attachment" do
      post = IntegrationPost.new
      post.list_of_images = [image_io(1)]
      post.add_image(image_io(2))

      post.list_of_images.size.should eq(2)
      post.have_images_changed?.should be_true
    end

    it "removes one attachment" do
      post = IntegrationPost.new
      post.list_of_images = [image_io(1), image_io(2)]

      post.remove_image(post.list_of_images[0])

      post.list_of_images.size.should eq(1)
      post.list_of_images[0].original_filename.should eq("image2.jpg")
    end

    it "clears all attachments" do
      post = IntegrationPost.new
      post.list_of_images = [image_io(1), image_io(2)]
      post.save

      post.remove_all_images

      post.list_of_images.should eq([] of Gemma::StoredFile)
      post.have_images_changed?.should be_true
    end

    it "promotes every cached file on save" do
      post = IntegrationPost.new
      post.list_of_images = [image_io(1), image_io(2)]
      post.list_of_images.map(&.storage_name).should eq(["temporary", "temporary"])

      post.save

      post.list_of_images.map(&.storage_name).should eq(["permanent", "permanent"])
    end

    it "sets the column in memory and clears the changed flag after save" do
      post = IntegrationPost.new
      post.list_of_images = [image_io(1), image_io(2)]
      post.save

      post.images_data.try(&.size).should eq(2)
      post.have_images_changed?.should be_false
    end

    it "deletes every stored file when the record is destroyed" do
      post = IntegrationPost.new
      post.list_of_images = [image_io(1), image_io(2)]
      post.save
      images = post.list_of_images.dup
      images.all?(&.exists_in_storage?).should be_true

      post.destroy

      images.none?(&.exists_in_storage?).should be_true
    end
  end

  describe "a custom uploader" do
    it "stores the file where the uploader says" do
      document = IntegrationDocument.new
      document.file = fakeio("document content", filename: "doc.pdf")
      document.save

      saved_file(document.file).storage_location.should start_with("test/")
    end
  end

  describe "edge cases" do
    it "keeps the file across saves without changes" do
      user = IntegrationUser.new
      user.avatar = fakeio("content")
      user.save
      avatar_id = saved_file(user.avatar).storage_location

      user.save

      saved_file(user.avatar).storage_location.should eq(avatar_id)
      user.has_avatar_changed?.should be_false
    end

    it "deletes the replaced file" do
      user = IntegrationUser.new
      user.avatar = fakeio("old content")
      user.save
      old_avatar = saved_file(user.avatar)

      user.avatar = fakeio("new content")
      user.has_avatar_changed?.should be_true
      user.save

      saved_file(user.avatar).storage_location.should_not eq(old_avatar.storage_location)
      old_avatar.exists_in_storage?.should be_false
    end

    it "has no file or URL for a new record" do
      user = IntegrationUser.new
      user.avatar.should be_nil
      user.url_of_avatar.should be_nil
    end
  end
end
