# Run from the checkout with crystal-alpha run examples/grant_with_validations.cr.
require "../src/gemma"
require "digest/crc32"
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
  validates_attached_file_size_of :avatar, maximum_size_in_bytes: 5_000_000_u32
  validates_attached_file_count_of :documents, maximum_number_of_files: 2_u8
end

# Inserts a private ancillary chunk before IEND so the PNG stays valid at
# the requested size. Length, type and CRC take twelve bytes per chunk.
private def avatar_png(size : UInt32) : IO::Memory
  png = File.read(File.join(__DIR__, "../spec/support/300x300.png")).to_slice
  padding = size - png.size.to_u32 - 12_u32
  image = IO::Memory.new(size)
  image.write(png[0...-12])
  image.write_bytes(padding, IO::ByteFormat::BigEndian)
  chunk_start = image.size
  image.write("paDd".to_slice)
  image.write(Bytes.new(padding))
  image.write_bytes(Digest::CRC32.checksum(image.to_slice[chunk_start..]), IO::ByteFormat::BigEndian)
  image.write(png[-12..])
  raise "Expected a #{size}-byte PNG" unless image.size == size
  image.rewind
end

Profile.adapter.open do |database|
  database.exec "CREATE TABLE profiles (id INTEGER PRIMARY KEY, avatar_data TEXT, documents_data TEXT)"
end

profile = Profile.new
raise "Accepted a missing avatar" if profile.save
profile.avatar = IO::Memory.new("plain text")
raise "Accepted text as an image" if profile.save

size_check = Profile.new
size_check.avatar = avatar_png(5_000_000_u32)
raise "Rejected a 5,000,000-byte PNG" unless size_check.valid?
size_check.avatar = avatar_png(5_000_001_u32)
raise "Accepted a 5,000,001-byte PNG" if size_check.valid?
unless size_check.errors.full_messages == ["Avatar is too large (maximum is 5000000 bytes)"]
  raise "Unexpected avatar errors: #{size_check.errors.full_messages}"
end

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
