require "../../src/gemma"

Gemma.configure do |config|
  config.temporary_storage = Gemma::Storage::Memory.new
  config.permanent_storage = Gemma::Storage::Memory.new
end

storage : Gemma::Storage::Base = Gemma.find_storage_named("permanent")
uploaded_file : Gemma::StoredFile = Gemma.upload_to_storage_named("permanent", IO::Memory.new("content"))
opened_file : IO = storage.open_file_for_reading("content")
file_url : String = storage.url_of_file_at("content")
file_exists : Bool = storage.does_file_exist_at?("content")
storage.delete_file_at("content")
