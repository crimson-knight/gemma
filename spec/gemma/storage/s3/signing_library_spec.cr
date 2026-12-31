require "../../../spec_helper"
# The only spec that names OpenSSL: it is the second opinion on Beryl.
require "openssl/digest"
require "openssl/hmac"

# Both libraries give the same bytes, so a signature cannot tell which of them
# made it. These counters can.
private module CallsToEachLibrary
  class_property openssl_hmac = 0_u32
  class_property openssl_hash = 0_u32
  class_property beryl_hmac = 0_u32

  def self.while_signing(& : ->) : {openssl_hmac: UInt32, beryl_hmac: UInt32, openssl_hash: UInt32}
    self.openssl_hmac = self.openssl_hash = self.beryl_hmac = 0_u32
    yield
    {openssl_hmac: openssl_hmac, beryl_hmac: beryl_hmac, openssl_hash: openssl_hash}
  end
end

class OpenSSL::HMAC
  def self.digest(algorithm : OpenSSL::Algorithm, key, data) : Bytes
    CallsToEachLibrary.openssl_hmac += 1
    previous_def
  end
end

class OpenSSL::Digest
  def initialize(@name : String)
    CallsToEachLibrary.openssl_hash += 1
    previous_def
  end
end

class Beryl::Crypto::V1::HashBasedMessageAuthenticationCode(D)
  def self.authenticate(message : Bytes | String, *, key : Bytes | String) : Bytes
    CallsToEachLibrary.beryl_hmac += 1
    previous_def
  end
end

private alias Signer = Gemma::Storage::S3::SignatureVersion4

private SIGNED_AT = Time.utc(2026, 12, 31, 23, 59, 59)

# HMAC reads its key in blocks of 64 bytes. SigV4 puts "AWS4" in front of the
# secret, so secrets of 59, 60 and 61 bytes give keys just below, at and just
# past one block. AWS issues 40.
private LIST_OF_SECRET_SIZES = [0_u16, 1_u16, 40_u16, 59_u16, 60_u16, 61_u16, 124_u16, 1000_u16]

private LIST_OF_OBJECT_KEYS = [
  "a",
  "two words.txt",
  "photos//2026/ a/b.jpg",
  "/leading and trailing/",
  "résumé/写真 ✓.jpg",
  "%41+&=?#~.txt",
  "k" * 1024, # the longest key S3 accepts
]

# SHA-256 works in blocks of 64 bytes and closes with 9 of its own: 55 bytes
# are the most that fit one block, and 56 the first that need two.
private LIST_OF_BODY_SIZES = [0_u32, 1_u32, 55_u32, 56_u32, 63_u32, 64_u32, 65_u32, 100_000_u32]

private def secret_of(size : UInt16) : String
  String.build { |io| size.times { |index| io << (33 + index % 94).unsafe_chr } }
end

private def body_of(size : UInt32) : Bytes
  Bytes.new(size.to_i32) { |index| (index * 31 % 256).to_u8 }
end

# Signs as Gemma 0.8.1 did, with OpenSSL.
private def signature_from_openssl(canonical_request : String, secret : String) : String
  request_hash = OpenSSL::Digest.new("SHA256").update(canonical_request).final.hexstring
  key = OpenSSL::HMAC.digest(:sha256, "AWS4#{secret}", "20261231")
  key = OpenSSL::HMAC.digest(:sha256, key, "eu-west-3")
  key = OpenSSL::HMAC.digest(:sha256, key, "s3")
  key = OpenSSL::HMAC.digest(:sha256, key, "aws4_request")
  OpenSSL::HMAC.hexdigest(:sha256, key, "AWS4-HMAC-SHA256\n20261231T235959Z\n20261231/eu-west-3/s3/aws4_request\n#{request_hash}")
end

private def signature_from_beryl(canonical_request : String, secret : String) : String
  hmac = Beryl::Crypto::V1::HMAC(Beryl::Crypto::V1::SHA256)
  request_hash = Beryl::Crypto::V1::SHA256.hexdigest(canonical_request)
  key = hmac.authenticate("20261231", key: "AWS4#{secret}")
  key = hmac.authenticate("eu-west-3", key: key)
  key = hmac.authenticate("s3", key: key)
  key = hmac.authenticate("aws4_request", key: key)
  hmac.authenticate("AWS4-HMAC-SHA256\n20261231T235959Z\n20261231/eu-west-3/s3/aws4_request\n#{request_hash}", key: key).hexstring
end

private def expect_both_libraries_to_agree(signature : Signer::Signature, secret : String) : Nil
  signature.hex_signature.should eq(signature_from_openssl(signature.canonical_request, secret))
  signature.hex_signature.should eq(signature_from_beryl(signature.canonical_request, secret))
end

private def calls_for_a_signed_header
  client = Gemma::Storage::S3::Client.new("eu-west-3", "AKIDEXAMPLE", secret_of(40_u16))
  CallsToEachLibrary.while_signing do
    client.build_signed_request("PUT", "bucket", "a", HTTP::Headers.new, body_of(64_u32), SIGNED_AT)
  end
end

private def calls_for_a_presigned_address
  signer = Signer.new("AKIDEXAMPLE", secret_of(40_u16), "eu-west-3")
  CallsToEachLibrary.while_signing do
    signer.presign("GET", "/a", "bucket.s3.eu-west-3.amazonaws.com", 1.second, SIGNED_AT)
  end
end

# Returns whether the compiler accepts Gemma with *list_of_flags*, and every
# file it reads for it or the reason it refuses.
private def required_files(list_of_flags : Array(String) = [] of String) : {Bool, String}
  output = IO::Memory.new
  arguments = ["tool", "dependencies", "src/gemma.cr", "--format", "flat", "--include", "/", "--no-color"] + list_of_flags
  status = Process.run(ENV["CRYSTAL"]? || "crystal-alpha", arguments, output: output, error: output)
  {status.success?, output.to_s}
end

describe Signer do
  describe "signatures from Beryl and OpenSSL" do
    it "are the same bytes for every signed header: each secret, object key and body" do
      cases = 0_u32
      LIST_OF_SECRET_SIZES.each do |secret_size|
        secret = secret_of(secret_size)
        client = Gemma::Storage::S3::Client.new("eu-west-3", "AKIDEXAMPLE", secret)
        LIST_OF_OBJECT_KEYS.each do |object_key|
          LIST_OF_BODY_SIZES.each do |body_size|
            body = body_of(body_size)
            request, signature = client.build_signed_request("PUT", "bucket", object_key, HTTP::Headers.new, body, SIGNED_AT)

            request.headers["X-Amz-Content-Sha256"].should eq(OpenSSL::Digest.new("SHA256").update(body).final.hexstring)
            expect_both_libraries_to_agree(signature, secret)
            cases += 1
          end
        end
      end
      cases.should eq(448)
    end

    it "are the same bytes for every presigned address: each secret, object key and lifetime" do
      cases = 0_u32
      LIST_OF_SECRET_SIZES.each do |secret_size|
        secret = secret_of(secret_size)
        signer = Signer.new("AKIDEXAMPLE", secret, "eu-west-3")
        LIST_OF_OBJECT_KEYS.each do |object_key|
          path = "/#{Signer.uri_encode(object_key, keep_slashes: true)}"
          [1.second, 604_800.seconds].each do |lifetime|
            _query, signature = signer.presign("GET", path, "bucket.s3.eu-west-3.amazonaws.com", lifetime, SIGNED_AT)
            expect_both_libraries_to_agree(signature, secret)
            cases += 1
          end
        end
      end
      cases.should eq(112)
    end
  end

  # One signature takes five HMACs: one for each of the four parts of the scope
  # and one for the request.
  describe "the library that signs" do
    {% if flag?(:use_openssl) %}
      it "is OpenSSL for all five HMACs with -Duse_openssl, and the hashes stay with Beryl" do
        five_from_openssl = {openssl_hmac: 5_u32, beryl_hmac: 0_u32, openssl_hash: 0_u32}
        calls_for_a_signed_header.should eq(five_from_openssl)
        calls_for_a_presigned_address.should eq(five_from_openssl)
      end
    {% else %}
      it "is Beryl for all five HMACs by default, and for the hashes" do
        five_from_beryl = {openssl_hmac: 0_u32, beryl_hmac: 5_u32, openssl_hash: 0_u32}
        calls_for_a_signed_header.should eq(five_from_beryl)
        calls_for_a_presigned_address.should eq(five_from_beryl)
      end
    {% end %}
  end

  describe "the files an app with Gemma requires" do
    it "names no part of OpenSSL by default" do
      succeeded, files = required_files
      succeeded.should be_true
      files.should contain("beryl/crypto.cr")
      files.lines.select(&.includes?("openssl")).should be_empty
    end

    it "names OpenSSL's HMAC with -Duse_openssl" do
      succeeded, files = required_files(["-Duse_openssl"])
      succeeded.should be_true
      files.should contain("openssl/hmac.cr")
    end

    it "refuses -Duse_openssl together with -Dwithout_openssl" do
      succeeded, message = required_files(["-Duse_openssl", "-Dwithout_openssl"])
      succeeded.should be_false
      message.should contain("Error: -Duse_openssl and -Dwithout_openssl contradict each other. " \
                             "Drop -Duse_openssl to sign S3 requests with Beryl, which needs no OpenSSL.")
    end
  end
end
