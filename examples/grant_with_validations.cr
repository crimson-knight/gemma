# Run from the checkout with crystal-alpha run examples/grant_with_validations.cr.
require "../src/gemma"
require "grant"
require "grant/adapter/sqlite/grant_engine"
require "../src/gemma/grant"

Grant::Connections << Grant::Adapter::Sqlite.new(name: "primary", url: "sqlite3::memory:")

Gemma.configure do |config|
  config.storages["cache"] = Gemma::Storage::Memory.new
  config.storages["store"] = Gemma::Storage::Memory.new
end

class Profile < Grant::Base
  connection primary
  table profiles
  column id : Int64, primary: true

  include Gemma::Grant::Attachable
  include Gemma::Grant::AttachmentValidators
  has_one_attached :avatar
  has_many_attached :documents

  validates_attachment_presence_of :avatar
  validates_attachment_type_of :avatar, accept: ["image/png", "image/jpeg"]
  validates_attachment_size_of :avatar, maximum: 5_000_000
  validates_attachment_count_of :documents, maximum: 2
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
profile.documents = [IO::Memory.new("one"), IO::Memory.new("two")]
raise "Rejected two documents" unless profile.valid?
profile.add_document(IO::Memory.new("three"))
raise "Accepted three documents" if profile.save

profile.remove_document(profile.documents.first)
profile.save!
saved = Profile.find!(profile.id)
raise "Expected two stored documents" unless saved.documents.size == 2
avatar = saved.avatar || raise "Missing avatar"
raise "Unexpected avatar type" unless avatar.mime_type == "image/png"
