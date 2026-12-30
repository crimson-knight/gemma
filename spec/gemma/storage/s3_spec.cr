require "../../spec_helper"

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
  Gemma::FileMetadata.new(original_filename: "résumé photo.jpg", mime_type: "image/jpeg", size_in_bytes: 50_i64)
end

describe Gemma::Storage::S3 do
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

      expect_raises(ArgumentError, /invalid HTTP header name/) do
        storage.write_file(FakeIO.new("hello"), "object")
      end
    end

    it "sends nothing when reading the upload fails" do
      put_count = 0
      WebMock.stub(:put, "#{S3_SPEC_HOST}/partial.bin").to_return do |_request|
        put_count += 1
        HTTP::Client::Response.new(200)
      end
      too_large = Gemma::SizeLimitedIO.new(IO::Memory.new("x" * 100), 10_i64)

      expect_raises(Gemma::FileExceedsMaximumSizeError) do
        s3_storage.write_file(too_large, "partial.bin")
      end

      put_count.should eq(0)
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

      error = expect_raises(Gemma::Storage::S3::UnexpectedResponseError) do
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
      expect_raises(Gemma::Storage::S3::UnexpectedResponseError) { s3_storage.does_file_exist_at?("ex.jpg") }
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
      expect_raises(ArgumentError, /1 to 604800 seconds/) { s3_storage.url_of_file_at("foo.jpg", expires_in: 0) }
      expect_raises(ArgumentError) { s3_storage.url_of_file_at("foo.jpg", expires_in: -5) }
      expect_raises(ArgumentError) { s3_storage.url_of_file_at("foo.jpg", expires_in: 8.days) }
      s3_storage.url_of_file_at("foo.jpg", expires_in: 7.days).should contain("X-Amz-Expires=604800")
    end

    it "takes expires_in as Float seconds and refuses any other type" do
      s3_storage.url_of_file_at("foo.jpg", expires_in: 60.0).should contain("X-Amz-Expires=60&")
      expect_raises(ArgumentError, /expires_in/) { s3_storage.url_of_file_at("foo.jpg", expires_in: "60") }
      expect_raises(ArgumentError, /expires_in/) { s3_storage.url_of_file_at("foo.jpg", expires_in: Float64::NAN) }
    end

    it "accepts expires_in as a Time::Span or seconds" do
      s3_storage.url_of_file_at("foo.jpg", expires_in: 1.hour).should contain("X-Amz-Expires=3600")
      s3_storage.url_of_file_at("foo.jpg", expires_in: 600).should contain("X-Amz-Expires=600")
    end
  end

  describe "#open_file_for_reading" do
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

      s3_storage(key_prefix: "prefix").open_file_for_reading("foo.jpg").gets_to_end.should eq("prefixed")
    end

    it "raises Gemma::FileNotFoundInStorageError for a missing object" do
      WebMock.stub(:get, "#{S3_SPEC_HOST}/missing.jpg").to_return(
        status: 404, body: "<Error><Code>NoSuchKey</Code></Error>")

      expect_raises(Gemma::FileNotFoundInStorageError, /NoSuchKey/) { s3_storage.open_file_for_reading("missing.jpg") }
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
      expect_raises(Gemma::Storage::S3::UnexpectedResponseError) { s3_storage.delete_file_at("foo.jpg") }
    end
  end
end
