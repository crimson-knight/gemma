require "../../src/gemma"

attacher = Gemma::FileAttachment.new
cached_file : Gemma::StoredFile? = attacher.attach_new_upload(IO::Memory.new("cached"))
stored_file : Gemma::StoredFile? = attacher.move_attached_file_to_permanent_storage
current_file : Gemma::StoredFile? = attacher.attached_file
is_attached : Bool = attacher.has_an_attached_file?
