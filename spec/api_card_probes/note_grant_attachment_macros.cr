require "json"
require "../../src/gemma"
require "grant"
require "../../src/gemma/grant"

class GemmaAPICardImage < Grant::Base
  table :api_card_probe_images

  column id : Int64, primary: true

  include Gemma::Grant::ModelWithAttachedFiles

  has_one_attached_file :avatar
  has_many_attached_files :documents
end

image = GemmaAPICardImage.new
avatar : Gemma::StoredFile? = image.avatar
url_of_avatar : String? = image.url_of_avatar
avatar_changed : Bool = image.has_avatar_changed?
image.avatar = IO::Memory.new("avatar")

image.add_document(IO::Memory.new("document"))
list_of_documents : Array(Gemma::StoredFile) = image.list_of_documents
documents_changed : Bool = image.have_documents_changed?
document = Gemma::StoredFile.new("document.pdf", "temporary")
image.remove_document(document)
image.remove_all_documents
