# Run from the checkout with crystal-alpha run examples/grant_usage.cr.
require "../src/gemma"
require "grant"
require "grant/adapter/sqlite/grant_engine"
require "../src/gemma/grant"

Grant::Connections << Grant::Adapter::Sqlite.new(name: "primary", url: "sqlite3::memory:")

Gemma.configure do |config|
  config.storages["cache"] = Gemma::Storage::Memory.new
  config.storages["store"] = Gemma::Storage::Memory.new
end

class AvatarUploader < Gemma::Uploader
  def generate_location(metadata : Gemma::Metadata) : String
    File.join("avatars", super)
  end
end

class User < Grant::Base
  connection primary
  table users
  column id : Int64, primary: true
  column first_name : String?

  include Gemma::Grant::Attachable
  has_one_attached :avatar, uploader: AvatarUploader
  has_many_attached :documents
end

User.adapter.open do |database|
  database.exec "CREATE TABLE users (id INTEGER PRIMARY KEY, first_name TEXT, avatar_data TEXT, documents_data TEXT)"
end

user = User.new(first_name: "Jo")
user.avatar = IO::Memory.new("avatar bytes")
user.add_document(IO::Memory.new("first draft"))
user.save!

saved = User.find!(user.id)
avatar = saved.avatar || raise "Missing avatar"
raise "Expected a promoted avatar" unless avatar.storage_key == "store" && avatar.id.starts_with?("avatars/")
document = saved.documents.first
raise "Unexpected document contents" unless document.open(&.gets_to_end) == "first draft"

# Removing a file changes the model immediately. Storage follows the commit.
saved.remove_document(document)
saved.avatar = nil
raise "Removed a file before save" unless document.exists? && avatar.exists?
saved.save!
raise "Left a file in storage" if document.exists? || avatar.exists?
