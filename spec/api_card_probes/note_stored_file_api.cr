require "../../src/gemma"

metadata : Gemma::FileMetadata = Gemma::FileMetadata.new(original_filename: "avatar.png")
uploaded_file = Gemma::StoredFile.new("avatar.png", "permanent", metadata)

file_id : String = uploaded_file.storage_location
storage_name : String = uploaded_file.storage_name
file_metadata : Gemma::FileMetadata = uploaded_file.metadata
file_size : UInt64? = uploaded_file.size_in_bytes
file_width : UInt32? = uploaded_file.width_in_pixels
file_url : String = uploaded_file.url
file_storage : Gemma::Storage::Base = uploaded_file.storage_holding_this_file
file_json : String = uploaded_file.to_json
