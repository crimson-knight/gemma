# Loads Grant on a SQLite file database for the specs that exercise
# `Gemma::Grant` against a real ORM, and defines the models they share.
require "./spec_helper"
require "grant"
require "grant/adapter/sqlite/grant_engine"
require "../src/gemma/grant"

GRANT_SPEC_DATABASE_PATH = File.join(Dir.tempdir, "gemma-grant-spec-#{Process.pid}.db")

Grant::Connections << Grant::Adapter::Sqlite.new(name: "sqlite", url: "sqlite3:#{GRANT_SPEC_DATABASE_PATH}")

class IntegrationUser < Grant::Base
  connection sqlite
  table integration_users

  column id : Int64, primary: true
  column first_name : String?

  include Gemma::Grant::ModelWithAttachedFiles
  include Gemma::Grant::AttachedFileValidationRules

  has_one_attached_file :avatar
end

class IntegrationPost < Grant::Base
  connection sqlite
  table integration_posts

  column id : Int64, primary: true
  column title : String?

  include Gemma::Grant::ModelWithAttachedFiles

  has_many_attached_files :images
end

# An uploader that stores files under `test/`.
class PrefixedLocationUploader < Gemma::Uploader
  def generate_storage_location_for(metadata : Gemma::FileMetadata) : String
    File.join("test", super)
  end
end

class IntegrationDocument < Grant::Base
  connection sqlite
  table integration_documents

  column id : Int64, primary: true

  include Gemma::Grant::ModelWithAttachedFiles

  has_one_attached_file :file, uploaded_with: PrefixedLocationUploader
end

# Two attachments with validators on each, from the persist probe.
class IntegrationProfile < Grant::Base
  connection sqlite
  table integration_profiles

  column id : Int64, primary: true

  include Gemma::Grant::ModelWithAttachedFiles
  include Gemma::Grant::AttachedFileValidationRules

  has_one_attached_file :avatar
  has_one_attached_file :cover

  validates_attached_file_size_of :avatar, maximum_size_in_bytes: 3
  validates_attached_file_type_of :cover, list_of_accepted_mime_types: ["image/*"]
end

# Two has_one_attached_file and one has_many_attached_files on one model, with a
# custom singular name and a callback that can fail after the write.
class IntegrationListing < Grant::Base
  connection sqlite
  table integration_listings

  column id : Int64, primary: true
  column title : String?

  include Gemma::Grant::ModelWithAttachedFiles
  include Gemma::Grant::AttachedFileValidationRules

  has_one_attached_file :photo
  has_one_attached_file :floor_plan, uploaded_with: PrefixedLocationUploader
  has_many_attached_files :documents, name_of_one_file: document_file

  validates_attached_file_type_of :photo, list_of_accepted_mime_types: ["image/*"]
  validates_attached_file_count_of :documents, maximum_number_of_files: 3

  property? fail_after_save = false

  after_save do
    raise IO::Error.new("after_save failed") if fail_after_save?
  end
end

GRANT_SPEC_SCHEMA = {
  "integration_users"     => "id INTEGER PRIMARY KEY, first_name TEXT, avatar_data TEXT",
  "integration_posts"     => "id INTEGER PRIMARY KEY, title TEXT, images_data TEXT",
  "integration_documents" => "id INTEGER PRIMARY KEY, file_data TEXT",
  "integration_profiles"  => "id INTEGER PRIMARY KEY, avatar_data TEXT, cover_data TEXT",
  "integration_listings"  => "id INTEGER PRIMARY KEY, title TEXT, photo_data TEXT, floor_plan_data TEXT, documents_data TEXT",
}

IntegrationUser.adapter.open do |database|
  GRANT_SPEC_SCHEMA.each do |table_name, columns|
    database.exec "DROP TABLE IF EXISTS #{table_name}"
    database.exec "CREATE TABLE #{table_name} (#{columns})"
  end
end

at_exit do
  {"", "-wal", "-shm"}.each { |suffix| File.delete?(GRANT_SPEC_DATABASE_PATH + suffix) }
end
