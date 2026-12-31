require "../../../spec_helper"
require "digest/sha256"

# Vectors from AWS's aws-sig-v4-test-suite, read from the copy vendored by
# mhart/aws4 at commit 9d00a5acf4df38ec80f6918fa7f17fc06492e01f
# (test/aws-sig-v4-test-suite/<case>/<case>.{req,creq,authz}).
private TEST_SUITE_ACCESS_KEY = "AKIDEXAMPLE"                              # secret-scan-gate:allow (AWS published example key)
private TEST_SUITE_SECRET_KEY = "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY" # secret-scan-gate:allow (AWS published example key)
private TEST_SUITE_TIME       = Time.utc(2015, 8, 30, 12, 36, 0)

# Vectors from the Amazon S3 API Reference, "Signature Calculations for the
# Authorization Header: Transferring Payload in a Single Chunk" and
# "Authenticating Requests: Using Query Parameters". The same values are
# asserted by s3s-project/s3s (crates/s3s-sigv4/src/methods.rs) and
# apache/arrow-rs-object-store (src/aws/credential.rs).
private S3_DOCS_ACCESS_KEY = "AKIAIOSFODNN7EXAMPLE"                     # secret-scan-gate:allow (AWS published example key)
private S3_DOCS_SECRET_KEY = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY" # secret-scan-gate:allow (AWS published example key)
private S3_DOCS_TIME       = Time.utc(2013, 5, 24)

private EMPTY_HASH = Gemma::Storage::S3::SignatureVersion4::EMPTY_PAYLOAD_HASH

private def test_suite_signer
  Gemma::Storage::S3::SignatureVersion4.new(TEST_SUITE_ACCESS_KEY, TEST_SUITE_SECRET_KEY, "us-east-1", "service")
end

private def test_suite_headers(extra_headers : Array({String, String}) = [] of {String, String}) : HTTP::Headers
  headers = HTTP::Headers.new
  headers.add("Host", "example.amazonaws.com")
  extra_headers.each { |(header_name, value)| headers.add(header_name, value) }
  headers.add("X-Amz-Date", "20150830T123600Z")
  headers
end

private def test_suite_authorization(signed_headers : String, hex_signature : String) : String
  "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, " \
  "SignedHeaders=#{signed_headers}, Signature=#{hex_signature}"
end

private def s3_docs_signer : Gemma::Storage::S3::SignatureVersion4
  Gemma::Storage::S3::SignatureVersion4.new(S3_DOCS_ACCESS_KEY, S3_DOCS_SECRET_KEY, "us-east-1")
end

private def no_query
  [] of {String, String}
end

describe Gemma::Storage::S3::SignatureVersion4 do
  describe "#sign with the aws-sig-v4-test-suite" do
    it "signs get-vanilla" do
      signature = test_suite_signer.sign("GET", "/", no_query, test_suite_headers, EMPTY_HASH, TEST_SUITE_TIME)

      signature.canonical_request.should eq(
        "GET\n/\n\nhost:example.amazonaws.com\nx-amz-date:20150830T123600Z\n\nhost;x-amz-date\n#{EMPTY_HASH}")
      signature.string_to_sign.should eq(
        "AWS4-HMAC-SHA256\n20150830T123600Z\n20150830/us-east-1/service/aws4_request\n" \
        "bb579772317eb040ac9ed261061d46c1f17a8133879d6129b6e1c25292927e63")
      signature.authorization_header.should eq(test_suite_authorization(
        "host;x-amz-date", "5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31"))
    end

    it "signs get-vanilla-query-order-key-case (sorts query keys)" do
      query = [{"Param2", "value2"}, {"Param1", "value1"}]
      signature = test_suite_signer.sign("GET", "/", query, test_suite_headers, EMPTY_HASH, TEST_SUITE_TIME)

      signature.canonical_request.lines[2].should eq("Param1=value1&Param2=value2")
      signature.hex_signature.should eq("b97d918cfa904a5beff61c982a1b6f458b799221646efd99d3219ec94cdf2500")
    end

    it "signs get-vanilla-query-unreserved (leaves unreserved bytes alone)" do
      unreserved = "-._~0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
      signature = test_suite_signer.sign("GET", "/", [{unreserved, unreserved}], test_suite_headers, EMPTY_HASH, TEST_SUITE_TIME)

      signature.hex_signature.should eq("9c3e54bfcdf0b19771a7f523ee5669cdf59bc7cc0884027167c21bb143a40197")
    end

    it "signs get-vanilla-utf8-query (percent-encodes UTF-8 bytes)" do
      signature = test_suite_signer.sign("GET", "/", [{"ሴ", "bar"}], test_suite_headers, EMPTY_HASH, TEST_SUITE_TIME)

      signature.canonical_request.lines[2].should eq("%E1%88%B4=bar")
      signature.hex_signature.should eq("2cdec8eed098649ff3a119c94853b13c643bcf08f8b0a1d91e12c9027818dd04")
    end

    it "signs get-vanilla-empty-query-key" do
      signature = test_suite_signer.sign("GET", "/", [{"Param1", "value1"}], test_suite_headers, EMPTY_HASH, TEST_SUITE_TIME)

      signature.hex_signature.should eq("a67d582fa61cc504c4bae71f336f98b97f1ea3c7a6bfe1b6e45aec72011b9aeb")
    end

    it "signs get-header-value-trim (trims and collapses header values)" do
      headers = test_suite_headers([{"My-Header1", " value1"}, {"My-Header2", %("a   b   c")}])
      signature = test_suite_signer.sign("GET", "/", no_query, headers, EMPTY_HASH, TEST_SUITE_TIME)

      signature.canonical_request.should contain(%(my-header1:value1\nmy-header2:"a b c"\n))
      signature.authorization_header.should eq(test_suite_authorization(
        "host;my-header1;my-header2;x-amz-date", "acc3ed3afb60bb290fc8d2dd0098b9911fcaa05412b367055dee359757a9c736"))
    end

    it "signs get-header-key-duplicate (joins repeated values in order)" do
      headers = test_suite_headers([{"My-Header1", "value2"}, {"My-Header1", "value2"}, {"My-Header1", "value1"}])
      signature = test_suite_signer.sign("GET", "/", no_query, headers, EMPTY_HASH, TEST_SUITE_TIME)

      signature.canonical_request.should contain("my-header1:value2,value2,value1\n")
      signature.hex_signature.should eq("c9d5ea9f3f72853aea855b47ea873832890dbdd183b4468f858259531a5138ea")
    end

    it "signs post-vanilla" do
      signature = test_suite_signer.sign("POST", "/", no_query, test_suite_headers, EMPTY_HASH, TEST_SUITE_TIME)

      signature.hex_signature.should eq("5da7c1a2acd57cee7505fc6676e4e544621c30862966e37dddb68e92efbe5d6b")
    end

    it "signs post-x-www-form-urlencoded (hashes the payload)" do
      headers = HTTP::Headers{
        "Content-Type" => "application/x-www-form-urlencoded",
        "Host"         => "example.amazonaws.com",
        "X-Amz-Date"   => "20150830T123600Z",
      }
      payload_hash = Digest::SHA256.hexdigest("Param1=value1")
      signature = test_suite_signer.sign("POST", "/", no_query, headers, payload_hash, TEST_SUITE_TIME)

      payload_hash.should eq("9095672bbd1f56dfc5b65f3e153adc8731a4a654192329106275f4c7b24d0b6e")
      signature.authorization_header.should eq(test_suite_authorization(
        "content-type;host;x-amz-date", "ff11897932ad3f4e8b18135d722051e5ac45fc38421b1da7b9d196a0fe09473a"))
    end
  end

  describe "a time from another time zone" do
    it "signs get-vanilla for the UTC day, although the local day is already the next" do
      local_time = TEST_SUITE_TIME.in(Time::Location.fixed(13 * 3600))
      local_time.day.should eq(31)
      signature = test_suite_signer.sign("GET", "/", no_query, test_suite_headers, EMPTY_HASH, local_time)

      signature.authorization_header.should eq(test_suite_authorization(
        "host;x-amz-date", "5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31"))
    end
  end

  # `SignatureVersion4` has no option for a session token yet. It signs one
  # that the caller passes as an ordinary header or query field.
  describe "Amazon's session token examples" do
    it "signs post-sts-header-before (the token is a signed header)" do
      # secret-scan-gate:allow (AWS published example token)
      session_token = "AQoDYXdzEPT//////////wEXAMPLEtc764bNrC9SAPBSM22wDOk4x4HIZ8j4FZTwdQWLWsKWHGBuFqwAeMicRXmxfpSPfIeoIYRqTflfKD8YUuwthAx7mSEI/" \
                      "qkPpKPi/kMcGdQrmGdeehM4IC1NtBmUpp2wUE8phUZampKsburEDy0KPkyQDYwT7WZ0wq5VSXDvp75YU9HFvlRd8Tx6q6fE8YQcHNVXAkiY9q6d+xo0rKwT38xVqr" \
                      "7ZD0u0iPPkUL64lIZbqBAz+scqKmlzm8FDrypNC9Yjc8fPOLn9FX9KSYvKTr4rvx3iSIlTJabIQwj2ICCR/oLxBA=="
      headers = test_suite_headers([{"X-Amz-Security-Token", session_token}])
      signature = test_suite_signer.sign("POST", "/", no_query, headers, EMPTY_HASH, TEST_SUITE_TIME)

      signature.string_to_sign.lines.last.should eq("c237e1b440d4c63c32ca95b5b99481081cb7b13c7e40434868e71567c1a882f6")
      signature.authorization_header.should eq(test_suite_authorization(
        "host;x-amz-date;x-amz-security-token", "85d96828115b5dc0cfc3bd16ad9e210dd772bbebba041836c64533a82be05ead"))
    end

    # From awslabs/aws-c-auth at commit 24bae874ee6964b56f1ccc9aac6cae220f699907
    # (tests/aws-signing-test-suite/v4/get-vanilla-with-session-token/query-*.txt).
    it "signs get-vanilla-with-session-token (the token is a query field)" do
      query = [
        {"X-Amz-Algorithm", "AWS4-HMAC-SHA256"},
        {"X-Amz-Credential", "AKIDEXAMPLE/20150830/us-east-1/service/aws4_request"},
        {"X-Amz-Date", "20150830T123600Z"},
        {"X-Amz-SignedHeaders", "host"},
        {"X-Amz-Expires", "3600"},
        {"X-Amz-Security-Token", "6e86291e8372ff2a2260956d9b8aae1d763fbf315fa00fa31553b73ebf194267"}, # secret-scan-gate:allow (AWS published example token)
      ]
      headers = HTTP::Headers{"Host" => "example.amazonaws.com"}
      signature = test_suite_signer.sign("GET", "/", query, headers, EMPTY_HASH, TEST_SUITE_TIME)

      signature.string_to_sign.lines.last.should eq("cb30434103085aa9e73780fc60dc9a9df818fd2a7b1de12a9f6f4d791f898761")
      signature.hex_signature.should eq("7ff2b50b376cb4d151970630573d6291dc128cc5c2a12ffb237f73cc53f67b6c")
    end
  end

  describe "#sign with the S3 documentation examples" do
    it "signs the GET Object example" do
      headers = HTTP::Headers{
        "Host"                 => "examplebucket.s3.amazonaws.com",
        "Range"                => "bytes=0-9",
        "x-amz-content-sha256" => EMPTY_HASH,
        "x-amz-date"           => "20130524T000000Z",
      }
      signature = s3_docs_signer.sign("GET", "/test.txt", no_query, headers, EMPTY_HASH, S3_DOCS_TIME)

      signature.canonical_request.should eq(
        "GET\n/test.txt\n\nhost:examplebucket.s3.amazonaws.com\nrange:bytes=0-9\n" \
        "x-amz-content-sha256:#{EMPTY_HASH}\nx-amz-date:20130524T000000Z\n\n" \
        "host;range;x-amz-content-sha256;x-amz-date\n#{EMPTY_HASH}")
      signature.string_to_sign.lines.last.should eq("7344ae5b7ee6c3e7e6b0fe0640412a37625d1fbfff95c48bbb2dc43964946972")
      signature.hex_signature.should eq("f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41")
    end

    it "signs the PUT Object example" do
      payload_hash = Digest::SHA256.hexdigest("Welcome to Amazon S3.")
      headers = HTTP::Headers{
        "Date"                 => "Fri, 24 May 2013 00:00:00 GMT",
        "Host"                 => "examplebucket.s3.amazonaws.com",
        "x-amz-content-sha256" => payload_hash,
        "x-amz-date"           => "20130524T000000Z",
        "x-amz-storage-class"  => "REDUCED_REDUNDANCY",
      }
      encoded_path = "/#{Gemma::Storage::S3::SignatureVersion4.uri_encode("test$file.text", keep_slashes: true)}"
      signature = s3_docs_signer.sign("PUT", encoded_path, no_query, headers, payload_hash, S3_DOCS_TIME)

      encoded_path.should eq("/test%24file.text")
      payload_hash.should eq("44ce7dd67c959e0d3524ffac1771dfbba87d2b6b4b4e99e42034a8b803f8b072")
      signature.string_to_sign.lines.last.should eq("9e0e90d9c76de8fa5b200d8c849cd5b8dc7a3be3951ddb7f6a76b4158342019d")
      signature.authorization_header.should eq(
        "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, " \
        "SignedHeaders=date;host;x-amz-content-sha256;x-amz-date;x-amz-storage-class, " \
        "Signature=98ad721746da40c64f1a55b78f14c238d841ea1380cd77a1b5971af0ece108bd")
    end
  end

  describe "#presign" do
    it "matches the S3 documentation presigned URL example" do
      signer = Gemma::Storage::S3::SignatureVersion4.new(S3_DOCS_ACCESS_KEY, S3_DOCS_SECRET_KEY, "us-east-1")
      query_string, signature = signer.presign("GET", "/test.txt", "examplebucket.s3.amazonaws.com", 86_400.seconds, S3_DOCS_TIME)

      signature.canonical_request.should eq(
        "GET\n/test.txt\n" \
        "X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=AKIAIOSFODNN7EXAMPLE%2F20130524%2Fus-east-1%2Fs3%2Faws4_request" \
        "&X-Amz-Date=20130524T000000Z&X-Amz-Expires=86400&X-Amz-SignedHeaders=host\n" \
        "host:examplebucket.s3.amazonaws.com\n\nhost\nUNSIGNED-PAYLOAD")
      query_string.should eq(
        "X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=AKIAIOSFODNN7EXAMPLE%2F20130524%2Fus-east-1%2Fs3%2Faws4_request" \
        "&X-Amz-Date=20130524T000000Z&X-Amz-Expires=86400&X-Amz-SignedHeaders=host" \
        "&X-Amz-Signature=aeeed9bbccd4d02ee5c0109b86d86835f995330da4c265957d157751f604d404")
    end

    context "at the boundary of the lifetimes S3 accepts" do
      it "signs one second and seven days" do
        {1.second => "X-Amz-Expires=1&", 604_800.seconds => "X-Amz-Expires=604800&"}.each do |lifetime, field|
          query_string, _signature = s3_docs_signer.presign("GET", "/test.txt", "examplebucket.s3.amazonaws.com", lifetime, S3_DOCS_TIME)
          query_string.should contain(field)
        end
      end
    end

    context "just past the boundary of the lifetimes S3 accepts" do
      it "refuses zero seconds and seven days and a second" do
        {0.seconds => "00:00:00", 604_801.seconds => "7.00:00:01"}.each do |lifetime, printed|
          expect_raises(ArgumentError, "presigned URL expiry must be 1 to 604800 seconds, got #{printed}") do
            s3_docs_signer.presign("GET", "/test.txt", "examplebucket.s3.amazonaws.com", lifetime, S3_DOCS_TIME)
          end
        end
      end
    end
  end

  describe ".uri_encode" do
    it "encodes reserved and non-ASCII bytes with uppercase hex" do
      Gemma::Storage::S3::SignatureVersion4.uri_encode("a b+c/é").should eq("a%20b%2Bc%2F%C3%A9")
    end

    it "keeps slashes for object keys when asked" do
      Gemma::Storage::S3::SignatureVersion4.uri_encode("dir/a b.jpg", keep_slashes: true).should eq("dir/a%20b.jpg")
    end
  end

  describe "#inspect" do
    it "leaves the secret key out" do
      signer = Gemma::Storage::S3::SignatureVersion4.new(S3_DOCS_ACCESS_KEY, S3_DOCS_SECRET_KEY, "us-east-1")
      signer.inspect.should_not contain(S3_DOCS_SECRET_KEY)
    end
  end
end
