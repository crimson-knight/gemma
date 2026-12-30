# Run from the checkout with crystal-alpha run examples/grant_with_validations.cr.
require "../src/gemma"
require "grant"
require "grant/adapter/sqlite/grant_engine"
require "../src/gemma/grant"

Grant::Connections << Grant::Adapter::Sqlite.new(name: "primary", url: "sqlite3::memory:")

Gemma.configure do |config|
  config.temporary_storage = Gemma::Storage::Memory.new
  config.permanent_storage = Gemma::Storage::Memory.new
end

class Profile < Grant::Base
  connection primary
  table profiles
  column id : Int64, primary: true

  include Gemma::Grant::ModelWithAttachedFiles
  include Gemma::Grant::AttachedFileValidationRules
  has_one_attached_file :avatar
  has_many_attached_files :documents

  validates_attached_file_presence_of :avatar
  validates_attached_file_type_of :avatar, list_of_accepted_mime_types: ["image/png", "image/jpeg"]
  validates_attached_file_size_of :avatar, maximum_size_in_bytes: 5_000_000_u64
  validates_attached_file_count_of :documents, maximum_number_of_files: 2
end

Profile.adapter.open do |database|
  database.exec "CREATE TABLE profiles (id INTEGER PRIMARY KEY, avatar_data TEXT, documents_data TEXT)"
end

profile = Profile.new
raise "Accepted a missing avatar" if profile.save
profile.avatar = IO::Memory.new("plain text")
raise "Accepted text as an image" if profile.save

File.open(File.join(__DIR__, "../spec/support/300x300.png")) do |image|
  profile.avatar = image
end
profile.list_of_documents = [IO::Memory.new("one"), IO::Memory.new("two")]
raise "Rejected two documents" unless profile.valid?
profile.add_document(IO::Memory.new("three"))
raise "Accepted three documents" if profile.save

profile.remove_document(profile.list_of_documents.first)
profile.save!
saved = Profile.find!(profile.id)
raise "Expected two stored documents" unless saved.list_of_documents.size == 2
avatar = saved.avatar || raise "Missing avatar"
raise "Unexpected avatar type" unless avatar.mime_type == "image/png"
