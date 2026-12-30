# What a visitor can send: file names, waiting-file references, bytes,
# declared types, sizes and link lifetimes.
require "../spec_helper"

# Lets an example read the limits a connection had when it was closed. Nil
# everywhere else.
class HTTP::Client
  class_property list_of_limits_seen_by_visitor_input : Array({Time::Span?, Time::Span?})?

  def close
    @@list_of_limits_seen_by_visitor_input.try &.<<({@read_timeout, @write_timeout})
    previous_def
  end
end

private S3_HOST = "https://visitor.s3.us-east-2.amazonaws.com"

private def visitor_s3 : Gemma::Storage::S3
  client = Gemma::Storage::S3::Client.new("us-east-2", "test_key", "test_secret")
  Gemma::Storage::S3.new(bucket_name: "visitor", client: client)
end

# Runs the block with "permanent" on S3 and returns the headers of its one PUT.
private def headers_put(&) : HTTP::Headers
  WebMock.reset
  sent = [] of HTTP::Headers
  WebMock.stub(:put, /\A#{S3_HOST}\//).to_return do |request|
    sent << request.headers
    HTTP::Client::Response.new(200)
  end
  Gemma.configure(&.permanent_storage=(visitor_s3))
  begin
    yield
  ensure
    reset_storages
  end
  sent.size == 1 || raise "setup: expected one PUT, saw #{sent.size}"
  sent.first
end

# How a browser is told to treat the object: {disposition, content type}.
private def served_as(headers : HTTP::Headers) : {String?, String?}
  {headers["Content-Disposition"]?.try(&.split(';').first), headers["Content-Type"]?}
end

private NEUTRAL_DOWNLOAD = {"attachment", "application/octet-stream"}

# Bytes the built-in sniffer does not know.
private def unknown_bytes : IO::Memory
  IO::Memory.new(Bytes[0, 1, 2, 3], false)
end

private class DeclaredTypeUploader < Gemma::Uploader
  include Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool

  def self.tool_used_to_detect_mime_type : Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool::MimeTypeTool
    Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool::MimeTypeTool::ContentTypeDeclaredByClient
  end
end

private class FilenameTypeUploader < Gemma::Uploader
  include Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool

  def self.tool_used_to_detect_mime_type : Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool::MimeTypeTool
    Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool::MimeTypeTool::FilenameExtension
  end
end

private class DimensionedUploader < Gemma::Uploader
  include Gemma::UploaderFeatures::RecordImageDimensions
end

# Counts the bytes it has handed out.
private class CountingSource < IO
  getter count : UInt64 = 0_u64

  def initialize(size : Int32)
    @source = IO::Memory.new("x" * size)
  end

  def read(slice : Bytes) : Int32
    handed_out = @source.read(slice)
    @count += handed_out
    handed_out
  end

  def write(slice : Bytes) : NoReturn
    raise IO::Error.new("read-only")
  end
end

private def mime_of(bytes : Bytes) : String?
  Gemma::FileTypeDetection::DetectMimeTypeFromFirstBytes.mime_type(bytes)
end

# A BMP file header and the start of its information header.
private def bmp_bytes(header_size : UInt32 = 40_u32, width : Int32 = 10, height : Int32 = 20, reserved : UInt32 = 0_u32, pixel_offset : UInt32 = 14_u32 + header_size) : Bytes
  io = IO::Memory.new
  little = IO::ByteFormat::LittleEndian
  io << "BM"
  io.write_bytes(14_u32 + header_size + 800_u32, little)
  io.write_bytes(reserved, little)
  io.write_bytes(pixel_offset, little)
  io.write_bytes(header_size, little)
  if header_size == 12
    io.write_bytes(width.to_u16, little)
    io.write_bytes(height.to_u16, little)
  else
    io.write_bytes(width, little)
    io.write_bytes(height, little)
  end
  io.write_bytes(1_u16, little)
  io.write_bytes(24_u16, little)
  (14 + header_size.to_i - io.size).clamp(0, nil).times { io.write_byte(0_u8) }
  io.to_slice
end

private def png_header(width : UInt32, height : UInt32) : Bytes
  io = IO::Memory.new
  io.write(Bytes[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
  io.write_bytes(13_u32, IO::ByteFormat::BigEndian)
  io << "IHDR"
  io.write_bytes(width, IO::ByteFormat::BigEndian)
  io.write_bytes(height, IO::ByteFormat::BigEndian)
  io.to_slice
end

# The bytes the walk builds its strings from: ASCII, and each kind of UTF-8
# lead and continuation byte, legal and illegal.
private WALK_BYTES = [0x61_u8, 0x80_u8, 0x90_u8, 0xA0_u8, 0xBF_u8, 0xC0_u8, 0xC2_u8, 0xE0_u8, 0xED_u8, 0xF0_u8, 0xF4_u8, 0xF5_u8, 0xFF_u8]

# Whether *tail* is the start of one UTF-8 character that was cut off.
private def cut_character?(tail : Bytes) : Bool
  completions = [0x80_u8, 0x90_u8, 0xA0_u8, 0xBF_u8]
  endings = [[] of UInt8]
  3.times do
    endings = endings.flat_map { |ending| completions.map { |byte| ending + [byte] } }
    found = endings.any? do |ending|
      candidate = String.new(Bytes.new((tail.to_a + ending).to_unsafe, tail.size + ending.size))
      candidate.valid_encoding? && candidate.size == 1
    end
    return true if found
  end
  false
end

# The rule, in one sentence: text is text when its bytes are valid UTF-8 up to
# a character cut at the very end.
private def text_by_the_rule?(bytes : Bytes) : Bool
  return true if String.new(bytes).valid_encoding?

  (1..Math.min(3, bytes.size)).any? do |cut|
    head = bytes[0, bytes.size - cut]
    !head.empty? && String.new(head).valid_encoding? && cut_character?(bytes[bytes.size - cut, cut])
  end
end

private def url_for(expires_in) : String
  visitor_s3.url_of_file_at("object", expires_in: expires_in)
end

private def stored_name(name : String) : Gemma::StoredFile
  file = Gemma.upload_to_storage_named("permanent", unknown_bytes, original_filename: name)
  file.original_filename == name || raise "setup: the name was changed"
  file
end

private def download_failure(file : Gemma::StoredFile) : String?
  too_long = nil
  file.download_to_temporary_file do |tempfile|
    size = File.basename(tempfile.path).bytesize
    # Linux refuses a name past 255 bytes; macOS counts characters instead.
    too_long = "a #{size}-byte temporary file name" if size > 255
  end
  too_long
rescue error
  "#{error.class}: #{error.message.to_s.sub(/'[^']*'/, "'...'")}"
end

# The proof for what a visitor sends.
#
# Facts: what is in storage, and how much of the source has been read.
# Moves: the visitor names a file, sends a reference, sends bytes and a type,
# sends more bytes than allowed, or asks for a link with a lifetime.
# Rules, in plain sentences:
ANY_NAME_DOWNLOADS   = "Every accepted file name can be downloaded."
A_FOLDER_IS_NO_FILE  = "A reference that names a folder is refused."
ONLY_SAFE_INLINE     = "A file that can carry web code is a download of the neutral type."
HEADERS_SAY_PICTURE  = "A file is a picture only when its header is a picture header."
LIMIT_BEFORE_READING = "At most the limit and one byte is read, and a limit is zero or more."
LIFETIMES_HAVE_NAMES = "A link lifetime outside 1 to 604,800 seconds is refused with a message."

private record VisitorCase, rule : String, label : String, holds : Proc(Bool)

private def refused_folder_reference? : Bool
  held = false
  with_file_system_storages do
    Gemma.upload_to_storage_named("temporary", IO::Memory.new("real"), storage_location: "avatars/real")
    begin
      Gemma::Uploader::FileAttachment.new.attach_temporary_file_from_reference(%({"id":"avatars","storage_key":"temporary"}))
    rescue Gemma::FileNotInTemporaryStorageError
      held = true
    rescue IO::Error
      held = false
    end
  end
  held
end

private def stopped_within?(limit : Int64, size : Int32) : Bool
  reset_storages
  source = CountingSource.new(size)
  Gemma.upload_to_storage_named("permanent", source, maximum_file_size_in_bytes: limit)
  size <= limit
rescue Gemma::FileExceedsMaximumSizeError
  (source || raise "Missing input").count <= limit + 1
rescue ArgumentError
  limit < 0
end

private def lifetime_answered?(expires_in) : Bool
  url_for(expires_in)
  true
rescue ArgumentError
  true
rescue OverflowError
  false
end

private def visitor_cases : Array(VisitorCase)
  cases = [] of VisitorCase
  {"a" * 255, "a" * 251 + ".dat", "a." + "b" * 253}.each do |name|
    cases << VisitorCase.new(ANY_NAME_DOWNLOADS, "#{name.bytesize}-byte name", -> { download_failure(stored_name(name)).nil? })
  end
  cases << VisitorCase.new(A_FOLDER_IS_NO_FILE, "avatars", -> { refused_folder_reference? })
  {"text/html", "image/svg+xml", "application/atom+xml", "text/xsl"}.each do |mime_type|
    cases << VisitorCase.new(ONLY_SAFE_INLINE, mime_type, -> do
      headers = headers_put do
        Gemma.find_storage_named("permanent").write_file(unknown_bytes, "object", Gemma::FileMetadata.new(original_filename: "page", mime_type: mime_type))
      end
      served_as(headers) == NEUTRAL_DOWNLOAD
    end)
  end
  cases << VisitorCase.new(HEADERS_SAY_PICTURE, "text that starts with BM", -> { mime_of("BMW 320i owner manual and notes for service".to_slice) != "image/bmp" })
  cases << VisitorCase.new(HEADERS_SAY_PICTURE, "a 40-byte BMP header", -> { mime_of(bmp_bytes) == "image/bmp" })
  { {0_i64, 0}, {0_i64, 1}, {10_i64, 10}, {10_i64, 11}, {10_i64, 12}, {-1_i64, 0} }.each do |limit, size|
    cases << VisitorCase.new(LIMIT_BEFORE_READING, "#{size} bytes, limit #{limit}", -> { limit < 0 ? refused_limit?(limit) : stopped_within?(limit, size) })
  end
  {0, 1, 604_800, 604_801, Int64::MAX, Float64::MAX}.each do |expires_in|
    cases << VisitorCase.new(LIFETIMES_HAVE_NAMES, expires_in.to_s, -> { lifetime_answered?(expires_in) })
  end
  cases
end

private def refused_limit?(limit : Int64) : Bool
  reset_storages
  Gemma.upload_to_storage_named("permanent", CountingSource.new(0), maximum_file_size_in_bytes: limit)
  false
rescue ArgumentError
  true
rescue Gemma::FileExceedsMaximumSizeError
  false
end

describe "what a visitor sends" do
  before_each { reset_storages }

  it "keeps only one to sixteen ASCII letters and digits in a download suffix" do
    {"a", "A123456789012345"}.each do |suffix|
      stored_name("x.#{suffix}").download_to_temporary_file { |file| File.extname(file.path).should eq(".#{suffix.downcase}") }
    end
    {"", "a" * 17, "å", "a-b"}.each do |suffix|
      stored_name("x.#{suffix}").filename_extension.should be_nil
    end
  end

  describe "downloading a file with any accepted name" do
    {
      "a 253-byte extension"           => "a." + "b" * 253,
      "a 252-byte multibyte extension" => "a." + "é" * 126,
    }.each do |label, name|
      it "downloads a file whose name has #{label}" do
        download_failure(stored_name(name)).should be_nil
      end
    end

    it "downloads a 255-byte name without an extension" do
      download_failure(stored_name("a" * 255)).should be_nil
    end

    it "downloads a 255-byte name with a short extension and keeps the extension" do
      stored_name("a" * 251 + ".dat").download_to_temporary_file do |tempfile|
        tempfile.path.should end_with(".dat")
      end
    end
  end

  describe "a waiting-file reference that names a folder" do
    it "is refused by the attacher with Gemma::FileNotInTemporaryStorageError" do
      with_file_system_storages do
        Gemma.upload_to_storage_named("temporary", IO::Memory.new("real"), storage_location: "avatars/real")

        expect_raises(Gemma::FileNotInTemporaryStorageError, %(no cached file "avatars")) do
          Gemma::Uploader::FileAttachment.new.attach_temporary_file_from_reference(%({"id":"avatars","storage_key":"temporary"}))
        end
      end
    end

    it "does not exist as a file on FileSystem storage" do
      with_file_system_storages do
        Gemma.upload_to_storage_named("temporary", IO::Memory.new("real"), storage_location: "avatars/real")

        Gemma.find_storage_named("temporary").does_file_exist_at?("avatars").should be_false
      end
    end

    it "is not opened by FileSystem storage" do
      with_file_system_storages do
        Gemma.upload_to_storage_named("temporary", IO::Memory.new("real"), storage_location: "avatars/real")

        expect_raises(Gemma::FileNotFoundInStorageError, %(file "avatars" not found on storage)) do
          Gemma.find_storage_named("temporary").open_file_for_reading("avatars").close
        end
      end
    end

    it "still attaches the file inside that folder" do
      with_file_system_storages do
        Gemma.upload_to_storage_named("temporary", IO::Memory.new("real"), storage_location: "avatars/real")
        attacher = Gemma::Uploader::FileAttachment.new

        attacher.attach_temporary_file_from_reference(%({"id":"avatars/real","storage_key":"temporary"}))

        attacher.attached_file.try(&.storage_location).should eq("avatars/real")
      end
    end
  end

  describe "a file that can carry web code is a download with the neutral type" do
    it "stores only allowed header and extension claims on unknown bytes" do
      {"image/png", "image/avif", "audio/mpeg", "video/mp4", "font/woff2", "application/json", "application/zip", "text/plain", "text/csv", "application/pdf", "application/msword", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"}.each do |claim|
        DeclaredTypeUploader.upload_to_storage_named("temporary", unknown_bytes, content_type_declared_by_client: claim).mime_type.should eq(claim)
      end
      FilenameTypeUploader.upload_to_storage_named("temporary", unknown_bytes, original_filename: "items.csv").mime_type.should eq("text/csv")
      {"image/x-XML", "font/svg", "audio/xmltest", "video/svgz", "application/x-custom", "image/"}.each do |claim|
        DeclaredTypeUploader.upload_to_storage_named("temporary", unknown_bytes, content_type_declared_by_client: claim).mime_type.should eq("application/octet-stream")
      end
    end

    # Types the built-in list leaves out, claimed by the client's header.
    {"application/atom+xml", "application/rss+xml", "application/rdf+xml", "text/xsl",
     "application/x-javascript", "application/mathml+xml"}.each do |declared|
      it "for a declared #{declared}" do
        headers = headers_put do
          DeclaredTypeUploader.upload_to_storage_named("permanent", unknown_bytes, original_filename: "page", content_type_declared_by_client: declared).mime_type.should eq("application/octet-stream")
        end

        served_as(headers).should eq(NEUTRAL_DOWNLOAD)
      end
    end

    # The same kinds, claimed by the file name's extension.
    {"atom", "rss", "rdf"}.each do |extension|
      it "for a file named .#{extension}" do
        headers = headers_put do
          FilenameTypeUploader.upload_to_storage_named("permanent", unknown_bytes, original_filename: "feed.#{extension}").mime_type.should eq("application/octet-stream")
        end

        served_as(headers).should eq(NEUTRAL_DOWNLOAD)
      end
    end

    # Types already on the list are downloads, but keep their active type.
    Gemma::FileTypeDetection::LIST_OF_MIME_TYPES_A_BROWSER_WOULD_RUN.each do |mime_type|
      it "for a file stored as #{mime_type}" do
        headers = headers_put do
          Gemma.find_storage_named("permanent").write_file(unknown_bytes, "object", Gemma::FileMetadata.new(original_filename: "page", mime_type: mime_type))
        end

        served_as(headers).should eq(NEUTRAL_DOWNLOAD)
      end
    end

    {
      "bytes with NUL named evil.html"          => {Bytes[0x3C, 0x68, 0x74, 0x6D, 0x6C, 0x3E, 0x00], "evil.html"},
      "invalid UTF-8 named evil.html"           => {Bytes[0x3C, 0x68, 0x74, 0x6D, 0x6C, 0x3E, 0xFF, 0x41, 0x42, 0x43, 0x44], "evil.html"},
      "bytes of unknown type that have no name" => {Bytes[0, 1, 2, 3], nil},
      "bytes of unknown type with a plain name" => {Bytes[0, 1, 2, 3], "data.bin"},
    }.each do |label, (bytes, filename)|
      it "for #{label}" do
        headers = headers_put { Gemma.upload_to_storage_named("permanent", IO::Memory.new(bytes), original_filename: filename) }

        served_as(headers).should eq(NEUTRAL_DOWNLOAD)
      end
    end

    {
      "an SVG after a DOCTYPE subset"                  => %q(<!DOCTYPE svg [ <!ENTITY a "b"> ]><svg/>),
      "an SVG after a comment longer than 1,024 bytes" => "<!--#{"c" * 1100}--><svg xmlns=\"http://www.w3.org/2000/svg\"><script>alert(1)</script></svg>",
      "an SVG after a second processing instruction"   => "<?xml version=\"1.0\"?><?xml-stylesheet href=\"a.css\"?><svg xmlns=\"http://www.w3.org/2000/svg\"><script>alert(1)</script></svg>",
      "an SVG with a namespaced root"                  => "<svg:svg xmlns:svg=\"http://www.w3.org/2000/svg\"><svg:script>alert(1)</svg:script></svg:svg>",
      "an SVG with a self-closing root"                => "<svg/>",
    }.each do |label, content|
      it "for #{label}" do
        mime_of(content.to_slice).should eq("image/svg+xml")
        headers = headers_put { Gemma.upload_to_storage_named("permanent", IO::Memory.new(content), original_filename: "drawing.svg") }

        served_as(headers).should eq(NEUTRAL_DOWNLOAD)
      end
    end

    it "overrides a claimed image type and signs both download headers" do
      headers = headers_put do
        DeclaredTypeUploader.upload_to_storage_named("permanent", unknown_bytes, content_type_declared_by_client: "image/png")
      end
      served_as(headers).should eq(NEUTRAL_DOWNLOAD)
      headers["Authorization"].should contain("content-disposition;content-length;content-type")
    end

    it "serves a recognized PDF as a download" do
      headers = headers_put { Gemma.upload_to_permanent_storage(IO::Memory.new(fixture_bytes("small.pdf")), original_filename: "small.pdf") }
      served_as(headers).should eq(NEUTRAL_DOWNLOAD)
    end

    {
      "image/png"  => "small.png",
      "image/jpeg" => "baseline.jpg",
      "image/gif"  => "small.gif",
      "image/webp" => "lossy.webp",

    }.each do |mime_type, basename|
      it "leaves #{mime_type} inline with its own type" do
        headers = headers_put { Gemma.upload_to_storage_named("permanent", IO::Memory.new(fixture_bytes(basename)), original_filename: basename) }

        served_as(headers).should eq({"inline", mime_type})
      end
    end
  end

  describe "a picture only with a real picture header" do
    note = "BMW 320i owner manual and notes for service"

    it "reads a text that starts with BM as text" do
      mime_of(note.to_slice).should eq("text/plain")
    end

    it "records no dimensions for a text that starts with BM" do
      file = DimensionedUploader.upload_to_storage_named("permanent", IO::Memory.new(note))

      {file.width_in_pixels, file.height_in_pixels}.should eq({nil, nil})
    end

    {
      "reserved bytes that are not zero"    => bmp_bytes(reserved: 1_u32),
      "a header size of 11"                 => bmp_bytes(header_size: 11_u32),
      "a header size of 13"                 => bmp_bytes(header_size: 13_u32),
      "a header size of 41"                 => bmp_bytes(header_size: 41_u32),
      "a header size of 125"                => bmp_bytes(header_size: 125_u32),
      "pixels that start inside the header" => bmp_bytes(pixel_offset: 25_u32),
    }.each do |label, bytes|
      it "does not call #{label} a BMP" do
        mime_of(bytes).should_not eq("image/bmp")
      end
    end

    it "gives no dimensions for a negative BMP width" do
      Gemma::FileTypeDetection::ReadDimensionsFromImageHeader.dimensions(bmp_bytes(width: -10)).should be_nil
    end

    {12_u32, 40_u32, 52_u32, 56_u32, 64_u32, 108_u32, 124_u32}.each do |header_size|
      it "reads a real BMP with a #{header_size}-byte header" do
        bytes = bmp_bytes(header_size: header_size)

        mime_of(bytes).should eq("image/bmp")
        Gemma::FileTypeDetection::ReadDimensionsFromImageHeader.dimensions(bytes).should eq({10, 20})
      end
    end

    it "reads a top-down BMP, whose height is negative" do
      Gemma::FileTypeDetection::ReadDimensionsFromImageHeader.dimensions(bmp_bytes(height: -20)).should eq({10, 20})
    end
  end

  it "requires a legal MP3 sample rate" do
    mime_of(Bytes[0xff, 0xfb, 0x98]).should eq("audio/mpeg")
    mime_of(Bytes[0xff, 0xfb, 0x9c]).should be_nil
  end

  it "reads VP8L dimensions at byte 25" do
    bytes = "RIFF\x00\x00\x00\x00WEBPVP8L\x05\x00\x00\x00\x2f\x01\x00\x00\x00".to_slice
    Gemma::FileTypeDetection::ReadDimensionsFromImageHeader.dimensions(bytes[0, 24]).should be_nil
    Gemma::FileTypeDetection::ReadDimensionsFromImageHeader.dimensions(bytes).should eq({2_u32, 1_u32})
  end

  describe "text only when its bytes are valid UTF-8" do
    {
      "an incomplete two-byte character"     => Bytes[0xC2],
      "an incomplete three-byte character"   => Bytes[0xE0, 0xA0],
      "an incomplete four-byte character"    => Bytes[0xF0, 0x90, 0x80],
      "one continuation byte"                => Bytes[0x80],
      "three continuation bytes"             => Bytes[0x80, 0x80, 0x80],
      "text ending in 0xFF"                  => Bytes[0x68, 0x65, 0x6C, 0x6C, 0x6F, 0xFF],
      "text ending in a stray continuation"  => Bytes[0x61, 0x80],
      "text ending in the illegal lead 0xC0" => Bytes[0x61, 0xC0],
      "text ending in the illegal lead 0xF5" => Bytes[0x61, 0xF5],
      "text ending in an overlong start"     => Bytes[0x61, 0xE0, 0x80],
      "text ending in a surrogate start"     => Bytes[0x61, 0xED, 0xA0],
      "text ending past U+10FFFF"            => Bytes[0x61, 0xF4, 0x90],
    }.each do |label, bytes|
      it "does not call #{label} text" do
        mime_of(bytes).should be_nil
      end
    end

    {"é" => 2, "€" => 3, "😀" => 4}.each do |character, width|
      (1...width).each do |kept|
        it "reads text cut after #{kept} of the #{width} bytes of #{character} as text" do
          mime_of("text #{character}".to_slice[0, 5 + kept]).should eq("text/plain")
        end
      end
    end

    it "follows the rule for every string of one to four of the walk's bytes" do
      cases = 0_u32
      broken = [] of String
      strings = [[] of UInt8]
      4.times do
        strings = strings.flat_map { |string| WALK_BYTES.map { |byte| string + [byte] } }
        strings.each do |string|
          cases += 1
          bytes = Bytes.new(string.to_unsafe, string.size)
          expected = text_by_the_rule?(bytes) ? "text/plain" : nil
          broken << bytes.hexstring unless mime_of(bytes) == expected
        end
      end

      fail "\"text is valid UTF-8 up to a cut character\" broken in #{broken.size} of #{cases} strings, first: #{broken.first}" unless broken.empty?
    end
  end

  describe "the size limit" do
    {0, 10}.each do |limit|
      it "takes a file of exactly #{limit} bytes" do
        Gemma.upload_to_storage_named("permanent", CountingSource.new(limit), maximum_file_size_in_bytes: limit.to_i64).size_in_bytes.should eq(limit)
      end

      it "refuses a file of #{limit + 1} bytes after reading no more than that" do
        source = CountingSource.new(limit + 1)

        expect_raises(Gemma::FileExceedsMaximumSizeError, "the file is larger than the #{limit}-byte limit") do
          Gemma.upload_to_storage_named("permanent", source, maximum_file_size_in_bytes: limit.to_i64)
        end
        source.count.should be <= limit + 1
      end

      {limit + 2, 1_000_000}.each do |size|
        it "reads at most #{limit + 1} of #{size} bytes under a #{limit}-byte limit" do
          source = CountingSource.new(size)

          expect_raises(Gemma::FileExceedsMaximumSizeError, "the file is larger than the #{limit}-byte limit") do
            Gemma.upload_to_storage_named("permanent", source, maximum_file_size_in_bytes: limit.to_i64)
          end
          source.count.should be <= limit + 1
        end
      end
    end

    {0, 5}.each do |size|
      it "refuses a limit of -1 with a message, for #{size} bytes" do
        source = CountingSource.new(size)

        expect_raises(ArgumentError, "maximum_file_size_in_bytes must be nonnegative") do
          Gemma.upload_to_storage_named("permanent", source, maximum_file_size_in_bytes: -1_i64)
        end
        source.count.should eq(0)
      end
    end
  end

  describe "a link's lifetime" do
    it "takes 1 second and 604,800 seconds" do
      url_for(1.second).should contain("X-Amz-Expires=1&")
      url_for(604_800).should contain("X-Amz-Expires=604800&")
      url_for(604_800.0).should contain("X-Amz-Expires=604800&")
    end

    {"0" => 0, "604,801" => 604_801, "604,801.0" => 604_801.0}.each do |label, expires_in|
      it "refuses #{label} with a message" do
        expect_raises(ArgumentError, "expires_in must be 1 to 604800 seconds, got #{expires_in}") { url_for(expires_in) }
      end
    end

    {"Int64::MAX" => Int64::MAX, "Time::Span::MAX" => Time::Span::MAX, "UInt64::MAX" => UInt64::MAX, "1e19" => 1e19, "-1e19" => -1e19,
     "Float64::MAX" => Float64::MAX}.each do |label, expires_in|
      it "refuses #{label} with a message" do
        description = expires_in.is_a?(Time::Span) ? "presigned URL expiry" : "expires_in"
        expect_raises(ArgumentError, "#{description} must be 1 to 604800 seconds, got #{expires_in}") { url_for(expires_in) }
      end
    end
  end

  describe "an S3 connection" do
    it "has a limit for reading and one for writing" do
      WebMock.stub(:put, "#{S3_HOST}/object").to_return(status: 200)
      limits = [] of {Time::Span?, Time::Span?}
      HTTP::Client.list_of_limits_seen_by_visitor_input = limits
      begin
        visitor_s3.write_file(unknown_bytes, "object")
      ensure
        HTTP::Client.list_of_limits_seen_by_visitor_input = nil
      end

      limits.size.should eq(1)
      limits.first[0].should_not be_nil
    end

    it "has a limit for writing" do
      WebMock.stub(:put, "#{S3_HOST}/object").to_return(status: 200)
      limits = [] of {Time::Span?, Time::Span?}
      HTTP::Client.list_of_limits_seen_by_visitor_input = limits
      begin
        visitor_s3.write_file(unknown_bytes, "object")
      ensure
        HTTP::Client.list_of_limits_seen_by_visitor_input = nil
      end

      limits.size == 1 || raise "setup: expected one connection"
      limits.first[1].should_not be_nil
    end
  end

  describe "the edges of each limit" do
    it "keeps a 255-byte name and cuts a 256-byte one to 255" do
      Gemma::Filename.remove_unsafe_characters_from("a" * 255).should eq("a" * 255)
      Gemma::Filename.remove_unsafe_characters_from("a" * 256).should eq("a" * 255)
    end

    it "accepts a 1,024-byte location and refuses 1,025" do
      Gemma::TemporaryFileReference.is_valid_storage_location?("a" * 1024).should be_true
      Gemma::TemporaryFileReference.is_valid_storage_location?("a" * 1025).should be_false
    end

    {65_536, 65_537}.each do |size|
      it "keeps at most 65,536 bytes of a #{size}-byte error body" do
        WebMock.stub(:delete, "#{S3_HOST}/object").to_return(status: 500, body_io: IO::Memory.new("x" * size))

        error = expect_raises(Gemma::Storage::S3::UnexpectedResponseError, "S3 DELETE /object failed with HTTP 500: #{"x" * 65_536}") { visitor_s3.delete_file_at("object") }
        error.response_body.bytesize.should eq(65_536)
      end
    end

    it "reads a PNG side of Int32::MAX and not one past it" do
      largest = Int32::MAX.to_u32
      Gemma::FileTypeDetection::ReadDimensionsFromImageHeader.dimensions(png_header(largest, largest)).should eq({Int32::MAX, Int32::MAX})
      Gemma::FileTypeDetection::ReadDimensionsFromImageHeader.dimensions(png_header(largest + 1, 1_u32)).should be_nil
      Gemma::FileTypeDetection::ReadDimensionsFromImageHeader.dimensions(png_header(1_u32, largest + 1)).should be_nil
    end

    it "gives no dimensions for a BMP side of Int32::MIN" do
      Gemma::FileTypeDetection::ReadDimensionsFromImageHeader.dimensions(bmp_bytes(width: Int32::MIN)).should be_nil
      Gemma::FileTypeDetection::ReadDimensionsFromImageHeader.dimensions(bmp_bytes(height: Int32::MIN)).should be_nil
    end
  end

  it "keeps every rule in every case" do
    cases = visitor_cases
    broken = cases.reject(&.holds.call).group_by(&.rule)

    unless broken.empty?
      summary = broken.map { |rule, list| "#{rule.inspect} broken by #{list.map(&.label.[0, 40]).join(", ")}" }
      fail "#{summary.join(" | ")} (#{cases.size} cases)"
    end
  end
end

describe "markup in the first bytes" do
  before_each { reset_storages }

  {"]", "'", "\""}.each do |punctuation|
    {"<!-- #{punctuation} -->", "<?pi #{punctuation} ?>"}.each do |entry|
      it "recognizes SVG with #{entry} in the internal subset" do
        mime_of("<!DOCTYPE svg [ #{entry} ]><svg/>".to_slice).should eq("image/svg+xml")
      end
    end
  end

  {
    "an entity declaration"              => %q(<!DOCTYPE svg [ <!ENTITY text "a]>b"> ]><svg/>),
    "a mixed-case prefixed tag"          => "\uFEFF \t<root><d.raw-2:SvG width='2'/></root>",
    "a nested tag after ordinary markup" => "<root><other/><SVG></SVG></root>",
  }.each do |label, sample|
    it "recognizes SVG with #{label}" do
      mime_of(sample.to_slice).should eq("image/svg+xml")
    end
  end

  {"<?xml version='1.0'?>", "<!-- open", "<?pi test?>", "<!DOCTYPE doc>", "<!doctype svg [", "\uFEFF \n<!-- a --><document/>"}.each do |opening|
    it "keeps #{opening.inspect} as XML without an SVG tag" do
      mime_of(opening.to_slice).should eq("application/xml")
    end
  end

  {"<3 you", "written <svg/>", "<svgish>", "</svg>", "<a:svg-text>", "<html><svg/>",
   "<?pi?><HTML lang='en'><svg/>", "<!-- header --><!doctype HTML><svg/>", "\uFEFF \n<!DOCTYPE html><html>"}.each do |sample|
    it "keeps #{sample.inspect} as plain text" do
      mime_of(sample.to_slice).should eq("text/plain")
    end
  end

  it "keeps XML when a long comment pushes the SVG root past the sample" do
    source = "<!--" + "a" * 262_144 + "--><svg/>"
    Gemma.upload_to_temporary_storage(IO::Memory.new(source)).mime_type.should eq("application/xml")
  end

  {"<!--", "<!DOCTYPE ["}.each do |opening|
    it "classifies 256 KiB of repeated #{opening} in under one second" do
      sample = (opening * (262_144 // opening.bytesize + 1)).byte_slice(0, 262_144)
      elapsed = Time.measure { mime_of(sample.to_slice).should eq("application/xml") }
      elapsed.should be < 1.second
    end
  end
end
