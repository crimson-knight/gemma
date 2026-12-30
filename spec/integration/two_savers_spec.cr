# Two people at once: two copies of one record that save different things, and
# two storage operations that share a folder.
require "../grant_helper"

# Two has_many_attached_files lists on one model, so that a rule for one list is
# checked for the other as well.
class TwoSaversGallery < Grant::Base
  connection sqlite
  table two_savers_galleries

  column id : Int64, primary: true

  include Gemma::Grant::ModelWithAttachedFiles

  has_many_attached_files :photos
  has_many_attached_files :plans
end

TwoSaversGallery.adapter.open do |database|
  database.exec "DROP TABLE IF EXISTS two_savers_galleries"
  database.exec "CREATE TABLE two_savers_galleries (id INTEGER PRIMARY KEY, photos_data TEXT, plans_data TEXT)"
end

# Lets one example act between `Dir.empty?` answering and its caller going on.
# The hook is nil everywhere else.
class Dir
  class_property after_two_savers_empty_check : Proc(String, Nil)?

  def self.empty?(path : Path | String) : Bool
    answer = previous_def
    @@after_two_savers_empty_check.try &.call(path.to_s)
    answer
  end
end

# A FileSystem storage that runs *after_folder_made* once, after an upload has
# made its folder and before it writes a byte there.
private class SteppedFileSystem < Gemma::Storage::FileSystem
  property after_folder_made : Proc(Nil)?

  private def prepare_path_for_write(storage_location : String) : String
    file_path = super
    if step = after_folder_made
      self.after_folder_made = nil
      step.call
    end
    file_path
  end
end

private def content_of(file : Gemma::StoredFile?) : String
  return "(none)" unless file
  file.exists_in_storage? ? file.open_for_reading(&.gets_to_end) : "(missing)"
end

private def contents_of(files : Array(Gemma::StoredFile)) : Array(String)
  files.map { |file| content_of(file) }
end

private def bytes_io(content : String) : IO::Memory
  IO::Memory.new(content)
end

private def saved!(record)
  record.save || raise "setup: save failed: #{record.errors.map(&.to_s)}"
  record
end

private def failure_of(& : ->) : Exception?
  yield
  nil
rescue error
  error
end

# The proof for records with attachments.
#
# Facts: the row's title, floor plan and documents, and the files in storage.
# Moves: each of two savers loads the row, changes one of the three, and saves.
# Rules, in plain sentences:
NAMED_FILES_EXIST  = "Every file the row names exists."
OTHER_COLUMNS_KEPT = "A save writes only what its saver changed."

private TWO_SAVERS_CHANGES = {:title, :floor_plan, :documents}

# Every order in which savers A and B can load and then save.
private TWO_SAVERS_ORDERS = [
  [{:a, :load}, {:a, :save}, {:b, :load}, {:b, :save}],
  [{:a, :load}, {:b, :load}, {:a, :save}, {:b, :save}],
  [{:a, :load}, {:b, :load}, {:b, :save}, {:a, :save}],
  [{:b, :load}, {:a, :load}, {:a, :save}, {:b, :save}],
  [{:b, :load}, {:a, :load}, {:b, :save}, {:a, :save}],
  [{:b, :load}, {:b, :save}, {:a, :load}, {:a, :save}],
]

private def change_and_save(record : IntegrationListing, change : Symbol, label : String) : Bool
  case change
  when :title      then record.title = label
  when :floor_plan then record.floor_plan = bytes_io(label)
  when :documents  then record.list_of_documents = [bytes_io(label)]
  end
  record.save
end

# Runs one order of moves on a new row and returns the rules it breaks.
private def rules_broken_by(order : Array({Symbol, Symbol}), change_of_a : Symbol, change_of_b : Symbol) : Array(String)
  reset_storages
  listing = IntegrationListing.new(title: "first")
  listing.floor_plan = bytes_io("first")
  listing.list_of_documents = [bytes_io("first")]
  saved!(listing)

  expected = {:title => "first", :floor_plan => "first", :documents => "first"}
  copies = {} of Symbol => IntegrationListing
  broken = [] of String
  loaded = {} of Symbol => String
  order.each do |saver, move|
    change = saver == :a ? change_of_a : change_of_b
    if move == :load
      loaded[saver] = expected[change]
      copies[saver] = IntegrationListing.find!(listing.id)
    else
      accepted = change_and_save(copies[saver], change, saver.to_s)
      if change != :title && loaded[saver] != expected[change]
        broken << "A stale file save reports the conflict." if accepted || copies[saver].errors[change] != ["was changed by someone else; reload and try again"]
      else
        broken << OTHER_COLUMNS_KEPT unless accepted
        expected[change] = saver.to_s
      end
    end
  end

  row = IntegrationListing.find!(listing.id)
  found = {
    :title      => row.title.to_s,
    :floor_plan => content_of(row.floor_plan),
    :documents  => contents_of(row.list_of_documents).join(","),
  }
  broken << NAMED_FILES_EXIST if found.values.any?(&.includes?("(missing)"))
  broken << OTHER_COLUMNS_KEPT unless found == expected
  broken
end

# The proof for two operations in one folder.
#
# Facts: the folder and the files in it.
# Moves: one upload or delete stops between two of its steps, and the other
# operation runs there.
# Rule, in a plain sentence:
BOTH_SUCCEED = "An upload and a delete in one folder both succeed."

# What each of the two operations raised, and whether the second one ran
# between the steps of the first.
private record FolderOutcome, ran_between : Bool, first : String?, second : String?

private def delete_inside_an_upload(root : String) : FolderOutcome
  storage = SteppedFileSystem.new(root)
  storage.write_file(bytes_io("old"), "avatars/old")
  between = false
  second = nil
  storage.after_folder_made = -> do
    between = true
    second = failure_of { storage.delete_file_at("avatars/old") }.try(&.class.name)
  end
  first = failure_of { storage.write_file(bytes_io("new"), "avatars/new") }.try(&.class.name)
  FolderOutcome.new(between, first, second)
end

# Runs *operation* right after the delete of "avatars/old" has found its
# folder empty.
private def inside_a_delete(root : String, &operation : Gemma::Storage::FileSystem ->) : FolderOutcome
  storage = Gemma::Storage::FileSystem.new(root)
  storage.write_file(bytes_io("old"), "avatars/old")
  folder = File.join(File.expand_path(root), "avatars")
  between = false
  second = nil
  Dir.after_two_savers_empty_check = ->(path : String) do
    if path == folder && !between
      between = true
      second = failure_of { operation.call(storage) }.try(&.class.name)
    end
  end
  first = failure_of { storage.delete_file_at("avatars/old") }.try(&.class.name)
  FolderOutcome.new(between, first, second)
ensure
  Dir.after_two_savers_empty_check = nil
end

private def in_a_new_root(& : String -> T) : T forall T
  root = temporary_root
  begin
    yield root
  ensure
    FileUtils.rm_rf(root)
  end
end

describe "two savers of one record" do
  before_each { reset_storages }

  it "a stale title save keeps the newer list, and its files exist" do
    post = IntegrationPost.new(title: "first")
    post.list_of_images = [bytes_io("old")]
    saved!(post)
    stale = IntegrationPost.find!(post.id)
    fresh = IntegrationPost.find!(post.id)
    fresh.list_of_images = [bytes_io("newer")]
    saved!(fresh)
    stale.title = "renamed"
    saved!(stale)

    row = IntegrationPost.find!(post.id)
    {row.title, contents_of(row.list_of_images)}.should eq({"renamed", ["newer"]})
  end

  it "a stale photo save keeps the newer documents list" do
    listing = IntegrationListing.new(title: "first")
    listing.list_of_documents = [bytes_io("old")]
    saved!(listing)
    stale = IntegrationListing.find!(listing.id)
    fresh = IntegrationListing.find!(listing.id)
    fresh.list_of_documents = [bytes_io("newer")]
    saved!(fresh)
    stale.photo = IO::Memory.new(File.read(File.join(SPEC_SUPPORT_DIRECTORY, "300x300.png")).to_slice)
    saved!(stale)

    contents_of(IntegrationListing.find!(listing.id).list_of_documents).should eq(["newer"])
  end

  it "a stale title save keeps the newer single file on a record that also has a list" do
    listing = IntegrationListing.new(title: "first")
    listing.floor_plan = bytes_io("old plan")
    saved!(listing)
    stale = IntegrationListing.find!(listing.id)
    fresh = IntegrationListing.find!(listing.id)
    fresh.floor_plan = bytes_io("newer plan")
    saved!(fresh)
    stale.title = "renamed"
    saved!(stale)

    content_of(IntegrationListing.find!(listing.id).floor_plan).should eq("newer plan")
  end

  it "each saver's list is kept when a record has two lists" do
    gallery = TwoSaversGallery.new
    gallery.list_of_photos = [bytes_io("old photo")]
    gallery.list_of_plans = [bytes_io("old plan")]
    saved!(gallery)
    first = TwoSaversGallery.find!(gallery.id)
    second = TwoSaversGallery.find!(gallery.id)
    first.list_of_photos = [bytes_io("newer photo")]
    saved!(first)
    second.list_of_plans = [bytes_io("newer plan")]
    saved!(second)

    row = TwoSaversGallery.find!(gallery.id)
    {contents_of(row.list_of_photos), contents_of(row.list_of_plans)}.should eq({["newer photo"], ["newer plan"]})
  end

  it "every order of two saves keeps the rules" do
    cases = 0_u32
    broken = Hash(String, Array(String)).new
    TWO_SAVERS_ORDERS.each do |order|
      TWO_SAVERS_CHANGES.each do |change_of_a|
        TWO_SAVERS_CHANGES.each do |change_of_b|
          cases += 1
          rules_broken_by(order, change_of_a, change_of_b).each do |rule|
            moves = order.map { |saver, move| "#{saver} #{move}" }.join(", ")
            (broken[rule] ||= [] of String) << "#{moves}; a changes #{change_of_a}, b changes #{change_of_b}"
          end
        end
      end
    end

    unless broken.empty?
      summary = broken.map { |rule, list| "#{rule.inspect} broken in #{list.size} of #{cases} cases, first: #{list.first}" }
      fail summary.join(" | ")
    end
  end

  it "keeps both changes on a record whose attachments are all single files" do
    profile = IntegrationProfile.new
    profile.avatar = bytes_io("old")
    saved!(profile)
    stale = IntegrationProfile.find!(profile.id)
    fresh = IntegrationProfile.find!(profile.id)
    fresh.avatar = bytes_io("new")
    saved!(fresh)
    stale.cover = IO::Memory.new(File.read(File.join(SPEC_SUPPORT_DIRECTORY, "300x300.png")).to_slice)
    saved!(stale)

    row = IntegrationProfile.find!(profile.id)
    content_of(row.avatar).should eq("new")
    row.cover.should_not be_nil
  end

  it "reads and keeps a list column that already holds a JSON array" do
    stored = Gemma.upload_to_storage_named("permanent", bytes_io("kept"))
    post = IntegrationPost.new(title: "row")
    saved!(post)
    IntegrationPost.adapter.open do |database|
      database.exec "UPDATE integration_posts SET images_data = ? WHERE id = ?", [stored].to_json, post.id
    end

    row = IntegrationPost.find!(post.id)
    contents_of(row.list_of_images).should eq(["kept"])
    row.title = "renamed"
    saved!(row)
    contents_of(IntegrationPost.find!(post.id).list_of_images).should eq(["kept"])
  end
end

describe "an upload and a delete in one folder" do
  it "both succeed when the delete empties the folder an upload just made" do
    in_a_new_root do |root|
      outcome = delete_inside_an_upload(root)

      outcome.should eq(FolderOutcome.new(true, nil, nil))
      Gemma::Storage::FileSystem.new(root).does_file_exist_at?("avatars/new").should be_true
    end
  end

  it "both succeed when a file lands after the delete found the folder empty" do
    in_a_new_root do |root|
      outcome = inside_a_delete(root, &.write_file(bytes_io("new"), "avatars/new"))

      outcome.should eq(FolderOutcome.new(true, nil, nil))
      Gemma::Storage::FileSystem.new(root).does_file_exist_at?("avatars/new").should be_true
    end
  end

  it "both deletes succeed when each finds the folder empty" do
    in_a_new_root do |root|
      inside_a_delete(root, &.delete_file_at("avatars/old")).should eq(FolderOutcome.new(true, nil, nil))
    end
  end

  it "keeps the rule in every order" do
    outcomes = {
      "a delete inside an upload" => in_a_new_root { |root| delete_inside_an_upload(root) },
      "an upload inside a delete" => in_a_new_root { |root| inside_a_delete(root, &.write_file(bytes_io("new"), "avatars/new")) },
      "a delete inside a delete"  => in_a_new_root { |root| inside_a_delete(root, &.delete_file_at("avatars/old")) },
    }
    broken = outcomes.reject { |_, outcome| outcome == FolderOutcome.new(true, nil, nil) }

    unless broken.empty?
      summary = broken.map { |order, outcome| "#{order}: #{outcome.first || outcome.second}" }
      fail "#{BOTH_SUCCEED.inspect} broken in #{broken.size} of #{outcomes.size} orders: #{summary.join(", ")}"
    end
  end
end
