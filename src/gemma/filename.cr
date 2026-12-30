module Gemma
  # Cleans a client-supplied filename before Gemma stores it as metadata or
  # sends it in a `Content-Disposition` header.
  module Filename
    MAX_BYTES = 255_u8

    # Bidirectional-text controls that can make "gpj.exe" display as
    # "exe.jpg".
    BIDI_CONTROLS = {'\u202A', '\u202B', '\u202C', '\u202D', '\u202E', '\u2066', '\u2067', '\u2068', '\u2069', '\u200E', '\u200F'}

    # Returns *filename* without directory components, control characters
    # or bidi overrides, cut to 255 bytes (keeping the extension), or nil
    # when nothing usable is left.
    #
    # ```
    # Gemma::Filename.remove_unsafe_characters_from("../../etc/passwd")        # => "passwd"
    # Gemma::Filename.remove_unsafe_characters_from("C:\\Users\\a\\photo.jpg") # => "photo.jpg"
    # Gemma::Filename.remove_unsafe_characters_from("   ")                     # => nil
    # ```
    def self.remove_unsafe_characters_from(filename : String?) : String?
      return unless filename

      cleaned = filename.scrub.split(/[\/\\]/).last
      cleaned = cleaned.gsub { |character| character.control? || BIDI_CONTROLS.includes?(character) ? "" : character }.strip
      return if cleaned.empty? || cleaned == "." || cleaned == ".."

      truncate(cleaned)
    end

    # Checks the suffix without its leading dot.
    def self.safe_extension?(extension : String) : Bool
      extension.bytesize <= 16 && extension.matches?(/\A[A-Za-z0-9]+\z/)
    end

    # Cuts *filename* to `MAX_BYTES`, keeping a short extension whole.
    private def self.truncate(filename : String) : String
      return filename if filename.bytesize <= MAX_BYTES

      extension = File.extname(filename)
      extension = "" unless safe_extension?(extension.lchop('.'))
      stem = filename.rchop(extension)
      stem = stem.byte_slice(0, MAX_BYTES - extension.bytesize).scrub("")
      stem + extension
    end
  end
end
