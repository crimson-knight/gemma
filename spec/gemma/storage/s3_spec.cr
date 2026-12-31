require "../../spec_helper"
require "digest/sha256"

private S3_SPEC_HOST = "https://test.s3.us-east-2.amazonaws.com"

private def s3_storage(key_prefix : String? = nil) : Gemma::Storage::S3
  client = Gemma::Storage::S3::Client.new("us-east-2", "test_key", "test_secret")
  Gemma::Storage::S3.new(
    bucket_name: "test",
    client: client,
    key_prefix: key_prefix,
    headers_sent_with_each_upload: {"x-amz-acl" => "private"}
  )
end

private def s3_metadata : Gemma::FileMetadata
  Gemma::FileMetadata.new(original_filename: "résumé photo.jpg", mime_type: "image/jpeg", size_in_bytes: 50_u64)
end

private def expect_upload_of(file_contents : IO, contents : String) : Nil
  sent_request = nil
  sent_body = nil
  WebMock.stub(:put, "#{S3_SPEC_HOST}/small.txt").to_return do |request|
    sent_request = request
    sent_body = WebMock.body(request).to_s
    HTTP::Client::Response.new(200)
  end

  s3_storage.write_file(file_contents, "small.txt")

  request = sent_request
  raise "the PUT never reached the stub" unless request
  sent_body.should eq(contents)
  request.headers["Content-Length"].should eq(contents.bytesize.to_s)
  request.headers["X-Amz-Content-Sha256"].should eq(Digest::SHA256.hexdigest(contents))
end

describe Gemma::Storage::S3 do
  it "uses the plain encoded address for public objects" do
    storage = Gemma::Storage::S3.new("test", s3_storage.client, key_prefix: "docs", are_files_public: true)
    storage.url_of_file_at("a b").should eq("#{S3_SPEC_HOST}/docs/a%20b")
    s3_storage.url_of_file_at("a b").should contain("X-Amz-Signature=")
  end

  describe "#object_key_for" do
    it "is the id without a prefix" do
      s3_storage.object_key_for("ex").should eq("ex")
    end

    it "puts the prefix in front of the id" do
      s3_storage(key_prefix: "prefix").object_key_for("ex").should eq("prefix/ex")
    end
  end

  describe "#write_file" do
    it "puts the object at the key" do
      WebMock.stub(:put, "#{S3_SPEC_HOST}/object").to_return(status: 200, body: "", headers: {"ETag" => "etag"})

      s3_storage.write_file(FakeIO.new("hello"), "object")
    end

    it "puts the object under the prefix" do
      WebMock.stub(:put, "#{S3_SPEC_HOST}/prefix/a/a/a.jpg").to_return(status: 200, body: "")

      s3_storage(key_prefix: "prefix").write_file(FakeIO.new, "a/a/a.jpg")
    end

    it "sends the body, the upload options, Content-Type and an RFC 6266 Content-Disposition, all signed" do
      sent_request = nil
      sent_body = nil
      WebMock.stub(:put, "#{S3_SPEC_HOST}/a/a/a.jpg").to_return do |request|
        sent_request = request
        sent_body = WebMock.body(request).to_s
        HTTP::Client::Response.new(200)
      end

      s3_storage.write_file(IO::Memory.new(fixture_bytes("baseline.jpg")), "a/a/a.jpg", s3_metadata)

      request = sent_request
      raise "the PUT never reached the stub" unless request
      sent_body.to_s.to_slice.should eq(fixture_bytes("baseline.jpg"))
      request.headers["Content-Disposition"].should eq(
        %(inline; filename="r%3Fsum%3F photo.jpg"; filename*=UTF-8''r%C3%A9sum%C3%A9%20photo.jpg))
      request.headers["Content-Type"].should eq("image/jpeg")
      request.headers["x-amz-acl"].should eq("private")
      request.headers["X-Amz-Content-Sha256"].should eq(Digest::SHA256.hexdigest(fixture_bytes("baseline.jpg")))
      request.headers["Authorization"].should contain("content-disposition;content-length;content-type;host;x-amz-acl;x-amz-content-sha256;x-amz-date")
      request.headers.has_key?("metadata").should be_false
    end

    it "streams the body with its Content-Length instead of chunked encoding" do
      sent_request = nil
      sent_body = nil
      WebMock.stub(:put, "#{S3_SPEC_HOST}/big.bin").to_return do |request|
        sent_request = request
        sent_body = WebMock.body(request).to_s
        HTTP::Client::Response.new(200)
      end
      bytes = Bytes.new(300_000) { |index| (index % 251).to_u8 }

      s3_storage.write_file(IO::Memory.new(bytes), "big.bin")

      request = sent_request
      raise "the PUT never reached the stub" unless request
      request.headers["Content-Length"].should eq("300000")
      request.headers.has_key?("Transfer-Encoding").should be_false
      request.headers["X-Amz-Content-Sha256"].should eq(Digest::SHA256.hexdigest(bytes))
      sent_body.to_s.to_slice.should eq(bytes)
    end

    it "refuses a configured header name that is not an HTTP token" do
      storage = Gemma::Storage::S3.new(
        bucket_name: "test",
        client: Gemma::Storage::S3::Client.new("us-east-2", "test_key", "test_secret"),
        headers_sent_with_each_upload: {"x-evil\r\nInjected" => "1"}
      )

      expect_raises(ArgumentError, "invalid HTTP header name #{"x-evil\r\nInjected".inspect}") do
        storage.write_file(FakeIO.new("hello"), "object")
      end
    end

    it "sends an empty file and signs the hash of no bytes" do
      expect_upload_of(IO::Memory.new, "")
    end

    context "at the boundary of the upload's size limit" do
      it "sends every byte and signs their hash" do
        expect_upload_of(Gemma::SizeLimitedIO.new(IO::Memory.new("x" * 10), 10_i64), "x" * 10)
      end
    end

    context "just past the boundary of the upload's size limit" do
      it "sends nothing" do
        put_count = 0
        WebMock.stub(:put, "#{S3_SPEC_HOST}/partial.bin").to_return do |_request|
          put_count += 1
          HTTP::Client::Response.new(200)
        end
        too_large = Gemma::SizeLimitedIO.new(IO::Memory.new("x" * 11), 10_i64)

        expect_raises(Gemma::FileExceedsMaximumSizeError, "the file is larger than the 10-byte limit") do
          s3_storage.write_file(too_large, "partial.bin")
        end

        put_count.should eq(0)
      end
    end

    it "sends an SVG as an attachment, so a browser never runs its script inline" do
      sent_request = nil
      WebMock.stub(:put, "#{S3_SPEC_HOST}/drawing.svg").to_return do |request|
        sent_request = request
        HTTP::Client::Response.new(200)
      end

      s3_storage.write_file(FakeIO.new("<svg><script>alert(1)</script></svg>"), "drawing.svg",
        Gemma::FileMetadata.new(original_filename: "drawing.svg", mime_type: "image/svg+xml"))

      request = sent_request
      raise "the PUT never reached the stub" unless request
      request.headers["Content-Disposition"].should start_with("attachment;")
      request.headers["Content-Type"].should eq("application/octet-stream")
      request.headers["Authorization"].should contain("content-disposition;content-length;content-type")
    end

    it "raises a UnexpectedResponseError with the status code and raw body when the service refuses" do
      WebMock.stub(:put, "#{S3_SPEC_HOST}/denied.jpg").to_return(
        status: 403, body: "<Error><Code>AccessDenied</Code><Message>Access Denied</Message></Error>")

      error = expect_raises(Gemma::Storage::S3::UnexpectedResponseError, "S3 PUT /denied.jpg failed with HTTP 403: <Error><Code>AccessDenied</Code><Message>Access Denied</Message></Error>") do
        s3_storage.write_file(FakeIO.new, "denied.jpg")
      end
      error.status_code.should eq(403)
      error.response_body.should contain("<Code>AccessDenied</Code>")
      error.message.should eq(
        "S3 PUT /denied.jpg failed with HTTP 403: <Error><Code>AccessDenied</Code><Message>Access Denied</Message></Error>")
    end
  end

  it "sends the detected Content-Type even when the configuration names one" do
    client = Gemma::Storage::S3::Client.new("us-east-2", "test_key", "test_secret")
    storage = Gemma::Storage::S3.new(bucket_name: "test", client: client, headers_sent_with_each_upload: {"content-type" => "application/octet-stream"})
    sent_request = nil
    WebMock.stub(:put, "#{S3_SPEC_HOST}/a.jpg").to_return do |request|
      sent_request = request
      HTTP::Client::Response.new(200)
    end

    storage.write_file(IO::Memory.new(fixture_bytes("baseline.jpg")), "a.jpg", s3_metadata)

    request = sent_request
    raise "the PUT never reached the stub" unless request
    request.headers.get("Content-Type").should eq(["image/jpeg"])
  end

  describe "#does_file_exist_at?" do
    it "is true when HEAD succeeds" do
      WebMock.stub(:head, "#{S3_SPEC_HOST}/a/a/a.jpg").to_return(status: 200, headers: {"Content-Type" => "binary/octet-stream"})
      s3_storage.does_file_exist_at?("a/a/a.jpg").should be_true
    end

    it "is false for 404" do
      WebMock.stub(:head, "#{S3_SPEC_HOST}/ex.jpg").to_return(status: 404)
      s3_storage.does_file_exist_at?("ex.jpg").should be_false
    end

    it "is false for 403, which S3 sends for missing keys without list permission" do
      WebMock.stub(:head, "#{S3_SPEC_HOST}/ex.jpg").to_return(status: 403)
      s3_storage.does_file_exist_at?("ex.jpg").should be_false
    end

    it "raises for a server error" do
      WebMock.stub(:head, "#{S3_SPEC_HOST}/ex.jpg").to_return(status: 503)
      expect_raises(Gemma::Storage::S3::UnexpectedResponseError, "S3 HEAD /ex.jpg failed with HTTP 503: (empty body)") { s3_storage.does_file_exist_at?("ex.jpg") }
    end
  end

  describe "#url_of_file_at" do
    it "returns a presigned virtual-hosted URL" do
      url = s3_storage.url_of_file_at("foo.jpg")

      url.should start_with("#{S3_SPEC_HOST}/foo.jpg?X-Amz-Algorithm=AWS4-HMAC-SHA256")
      url.should contain("X-Amz-Expires=86400")
      url.should contain("X-Amz-Signature=")
    end

    it "returns a presigned URL under the prefix" do
      s3_storage(key_prefix: "prefix").url_of_file_at("foo.jpg").should start_with("#{S3_SPEC_HOST}/prefix/foo.jpg?")
    end

    it "refuses an expiry S3 would reject: zero, negative, or over seven days" do
      expect_raises(ArgumentError, "expires_in must be 1 to 604800 seconds, got 0") { s3_storage.url_of_file_at("foo.jpg", expires_in: 0) }
      expect_raises(ArgumentError, "expires_in must be 1 to 604800 seconds, got -5") { s3_storage.url_of_file_at("foo.jpg", expires_in: -5) }
      expect_raises(ArgumentError, "presigned URL expiry must be 1 to 604800 seconds, got #{8.days}") { s3_storage.url_of_file_at("foo.jpg", expires_in: 8.days) }
      s3_storage.url_of_file_at("foo.jpg", expires_in: 7.days).should contain("X-Amz-Expires=604800")
    end

    it "takes expires_in as Float seconds and refuses any other type" do
      s3_storage.url_of_file_at("foo.jpg", expires_in: 60.0).should contain("X-Amz-Expires=60&")
      expect_raises(ArgumentError, %(expires_in must be a Time::Span or a number of seconds, got "60")) { s3_storage.url_of_file_at("foo.jpg", expires_in: "60") }
      expect_raises(ArgumentError, "expires_in must be 1 to 604800 seconds, got #{Float64::NAN}") { s3_storage.url_of_file_at("foo.jpg", expires_in: Float64::NAN) }
    end

    it "accepts expires_in as a Time::Span or seconds" do
      s3_storage.url_of_file_at("foo.jpg", expires_in: 1.hour).should contain("X-Amz-Expires=3600")
      s3_storage.url_of_file_at("foo.jpg", expires_in: 600).should contain("X-Amz-Expires=600")
    end
  end

  describe "#open_file_for_reading" do
    it "limits streamed and buffered downloads including the first byte past the cap" do
      s3_storage.maximum_download_size_in_bytes.should eq(5_368_709_120_u64)
      storage = Gemma::Storage::S3.new("test", s3_storage.client, maximum_download_size_in_bytes: 3_u64)
      stream = IO::Memory.new("abcde")
      WebMock.stub(:get, "#{S3_SPEC_HOST}/large").to_return(body_io: stream)
      expect_raises(Gemma::FileExceedsMaximumSizeError, "the file is larger than the 3-byte limit") do
        storage.open_file_for_reading("large")
      end
      stream.pos.should eq(4)
      WebMock.stub(:get, "#{S3_SPEC_HOST}/buffered").to_return(body: "abcd")
      expect_raises(Gemma::FileExceedsMaximumSizeError, "the file is larger than the 3-byte limit") do
        storage.open_file_for_reading("buffered")
      end
      WebMock.stub(:get, "#{S3_SPEC_HOST}/exact").to_return(body: "abc")
      input = storage.open_file_for_reading("exact")
      begin
        input.gets_to_end.should eq("abc")
      ensure
        input.close
      end
    end

    it "returns the whole object spooled to an unlinked file, rewound to position 0" do
      WebMock.stub(:get, "#{S3_SPEC_HOST}/foo.jpg").to_return(body_io: IO::Memory.new("object bytes"))

      io = s3_storage.open_file_for_reading("foo.jpg")

      raise "expected a File" unless io.is_a?(File)
      File.exists?(io.path).should be_false
      io.pos.should eq(0)
      io.gets_to_end.should eq("object bytes")
      io.close
    end

    it "reads the object under the prefix" do
      WebMock.stub(:get, "#{S3_SPEC_HOST}/prefix/foo.jpg").to_return(body_io: IO::Memory.new("prefixed"))

      input = s3_storage(key_prefix: "prefix").open_file_for_reading("foo.jpg")
      begin
        input.gets_to_end.should eq("prefixed")
      ensure
        input.close
      end
    end

    it "raises Gemma::FileNotFoundInStorageError for a missing object" do
      WebMock.stub(:get, "#{S3_SPEC_HOST}/missing.jpg").to_return(
        status: 404, body: "<Error><Code>NoSuchKey</Code></Error>")

      expect_raises(Gemma::FileNotFoundInStorageError, %(file "missing.jpg" not found on storage: S3 GET /missing.jpg failed with HTTP 404: <Error><Code>NoSuchKey</Code></Error>)) { s3_storage.open_file_for_reading("missing.jpg") }
    end
  end

  describe "#delete_file_at" do
    it "deletes objects" do
      WebMock.stub(:delete, "#{S3_SPEC_HOST}/foo.jpg").to_return(status: 204)
      s3_storage.delete_file_at("foo.jpg").should be_nil
    end

    it "deletes objects under the prefix" do
      WebMock.stub(:delete, "#{S3_SPEC_HOST}/prefix/foo.jpg").to_return(status: 204)
      s3_storage(key_prefix: "prefix").delete_file_at("foo.jpg").should be_nil
    end

    it "raises when the service refuses the delete" do
      WebMock.stub(:delete, "#{S3_SPEC_HOST}/foo.jpg").to_return(status: 403)
      expect_raises(Gemma::Storage::S3::UnexpectedResponseError, "S3 DELETE /foo.jpg failed with HTTP 403: (empty body)") { s3_storage.delete_file_at("foo.jpg") }
    end
  end
end
