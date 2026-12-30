require "../../grant_helper"

# A private database keeps the walk's complete row inventory independent of
# the order in which the other Grant examples ran.
Grant::Connections << Grant::Adapter::Sqlite.new(name: "record_walk", url: "sqlite3::memory:")

class AttachmentRecord < Grant::Base
  connection record_walk
  table attachment_records
  column id : Int64, primary: true
  column title : String?

  include Gemma::Grant::ModelWithAttachedFiles
  has_one_attached_file :cover
  has_many_attached_files :pages

  property? halt_update = false
  property observed : Gemma::StoredFile?

  before_save do
    self.observed = cover
    abort!("stopped after promotion") if title == "abort"
    raise IO::Error.new("write interrupted") if title == "raise"
  end

  around_update do |block|
    block.call unless halt_update?
  end
end

AttachmentRecord.adapter.open do |database|
  database.exec "CREATE TABLE attachment_records (id INTEGER PRIMARY KEY, title TEXT UNIQUE, cover_data TEXT, pages_data TEXT)"
end

def reset_attachment_records : Nil
  reset_storages
  AttachmentRecord.adapter.open(&.exec("DELETE FROM attachment_records"))
end

def saved_attachment_record : AttachmentRecord
  book = AttachmentRecord.new
  book.cover = IO::Memory.new("original")
  book.list_of_pages = [IO::Memory.new("first"), IO::Memory.new("second")]
  book.save!
  book
end
