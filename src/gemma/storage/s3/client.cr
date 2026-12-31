require "beryl/crypto"
require "http/client"
require "uri"
require "./addressing_style"
require "./unexpected_response_error"
require "./signature_version4"

module Gemma
  module Storage
    class S3 < Storage::Base
      # A small S3 client that covers what `Gemma::Storage::S3` needs:
      # put, get, head and delete of single objects, plus presigned GET URLs.
      # Requests are signed with `SignatureVersion4`; responses are never parsed as
      # XML. A failed request raises `UnexpectedResponseError` with the status code and
      # the raw body.
      #
      # ```
      # # AWS
      # client = Gemma::Storage::S3::Client.new("us-east-2", "key", "secret")
      #
      # # DigitalOcean Spaces (virtual-hosted URLs by default)
      # client = Gemma::Storage::S3::Client.new("nyc3", "key", "secret",
      #   endpoint_url: "https://nyc3.digitaloceanspaces.com")
      #
      # # MinIO or another local endpoint (path-style URLs by default)
      # client = Gemma::Storage::S3::Client.new("us-east-1", "key", "secret",
      #   endpoint_url: "http://localhost:9000")
      # ```
      #
      # Each request opens its own `HTTP::Client`, so one `Client` is safe to
      # share across fibers.
      class Client
        CONNECT_TIMEOUT        = 10.seconds
        READ_TIMEOUT           = 60.seconds
        WRITE_TIMEOUT          = 60.seconds
        ERROR_BODY_LIMIT_BYTES = 65_536_u32
        SPACES_HOST_SUFFIX     = ".digitaloceanspaces.com"

        # Where a request goes: the host (with a non-default port) and the
        # URI-encoded path.
        private record RequestTarget, host_header : String, connect_host : String, encoded_path : String

        getter region_name : String
        getter access_key_id : String
        getter endpoint_url : URI
        getter addressing_style : AddressingStyle

        # Creates a client for *region_name*.
        #
        # *endpoint_url* defaults to AWS (`https://s3.<region_name>.amazonaws.com`).
        # *addressing_style* defaults to `AddressingStyle::BucketInHostName` for
        # AWS and DigitalOcean Spaces, and to `AddressingStyle::BucketInPath` for any
        # other endpoint (MinIO, Ceph, a local test server).
        def initialize(
          @region_name : String,
          @access_key_id : String,
          secret_access_key : String,
          endpoint_url : String? = nil,
          addressing_style : AddressingStyle? = nil,
        )
          @signer = SignatureVersion4.new(@access_key_id, secret_access_key, @region_name)
          @endpoint_url = endpoint_url ? self.class.parse_endpoint(endpoint_url) : URI.parse("https://s3.#{@region_name}.amazonaws.com")
          @addressing_style = addressing_style || self.class.default_addressing_style(endpoint_url, @endpoint_url)
        end

        # Hides the secret key from `inspect` output, which can reach logs.
        def inspect(io : IO) : Nil
          io << "#<" << self.class << " region=" << @region_name.inspect
          io << " endpoint=" << @endpoint_url.to_s.inspect << " addressing_style=" << @addressing_style << '>'
        end

        # Uploads *body* as the object *key*. *headers* are sent and signed
        # as given (e.g. `Content-Type`, `Content-Disposition`, `x-amz-acl`).
        # Returns the response headers (`ETag` and friends).
        # :nodoc:
        def put_object(bucket : String, key : String, body : Bytes, headers : Hash(String, String) = Hash(String, String).new) : HTTP::Headers
          request_headers = HTTP::Headers.new
          headers.each do |header_name, value|
            ensure_header_name_is_a_token(header_name)
            request_headers[header_name] = value
          end

          perform("PUT", bucket, key, request_headers, body, Beryl::Crypto::V1::SHA256.hexdigest(body)) do |response|
            response.headers
          end
        end

        # Uploads *size* bytes read from *body* as the object *key*, without
        # holding them in memory. *payload_hash* is the lowercase hex SHA-256
        # of those bytes, which SigV4 signs; S3 rejects the PUT when the
        # bytes it receives hash differently.
        # :nodoc:
        def put_object(bucket : String, key : String, body : IO, size : UInt64, payload_hash : String, headers : Hash(String, String) = Hash(String, String).new) : HTTP::Headers
          request_headers = HTTP::Headers.new
          headers.each do |header_name, value|
            ensure_header_name_is_a_token(header_name)
            request_headers[header_name] = value
          end
          request_headers["Content-Length"] = size.to_s

          perform("PUT", bucket, key, request_headers, body, payload_hash) do |response|
            response.headers
          end
        end

        # Streams the object *key*: yields the successful response, whose
        # `body_io` holds the object bytes. The connection closes when the
        # block returns, so copy the body inside the block.
        # :nodoc:
        def get_object(bucket : String, key : String, & : HTTP::Client::Response -> T) : T forall T
          perform("GET", bucket, key, HTTP::Headers.new, nil) do |response|
            yield response
          end
        end

        # Returns the headers of the object *key*. A missing object raises
        # `UnexpectedResponseError` with status 404 (403 when the credentials may not
        # list the bucket).
        # :nodoc:
        def head_object(bucket : String, key : String) : HTTP::Headers
          perform("HEAD", bucket, key, HTTP::Headers.new, nil) do |response|
            response.headers
          end
        end

        # Deletes the object *key*. S3 answers 204 whether or not the object
        # existed; returns true for any 2xx answer.
        # :nodoc:
        def delete_object(bucket : String, key : String) : Bool
          perform("DELETE", bucket, key, HTTP::Headers.new, nil) do |response|
            response.success?
          end
        end

        # Returns the encoded address of a public object.
        # :nodoc:
        def public_url_for_object(bucket : String, key : String) : String
          target = request_target(bucket, key)
          "#{@endpoint_url.scheme}://#{target.host_header}#{target.encoded_path}"
        end

        # Returns a presigned URL for *key* (SigV4 query-string
        # authentication), valid for *expires_in*. The URL uses this client's
        # addressing style, so a Spaces URL reads
        # `https://<bucket>.<region_name>.digitaloceanspaces.com/<key>?X-Amz-...`.
        # :nodoc:
        def presigned_url(
          bucket : String,
          key : String,
          expires_in : Time::Span = 1.day,
          http_method : String = "GET",
          signed_at : Time = Time.utc,
        ) : String
          target = request_target(bucket, key)
          query_string, _signature = @signer.presign(http_method, target.encoded_path, target.host_header, expires_in, signed_at)
          "#{@endpoint_url.scheme}://#{target.host_header}#{target.encoded_path}?#{query_string}"
        end

        # Signs a request without sending it. `put_object` and the other
        # operations use it; specs use it to inspect the canonical request.
        # :nodoc:
        # collar: none, it refuses nothing itself; client_spec signs no body, an empty one and one byte.
        def build_signed_request(
          http_method : String,
          bucket : String,
          key : String,
          headers : HTTP::Headers,
          body : Bytes?,
          signed_at : Time = Time.utc,
        ) : {HTTP::Request, SignatureVersion4::Signature}
          payload_hash = body ? Beryl::Crypto::V1::SHA256.hexdigest(body) : SignatureVersion4::EMPTY_PAYLOAD_HASH
          sign_payload(http_method, bucket, key, headers, body, payload_hash, signed_at)
        end

        private def sign_payload(
          http_method : String,
          bucket : String,
          key : String,
          headers : HTTP::Headers,
          body : Bytes | IO?,
          payload_hash : String,
          signed_at : Time = Time.utc,
        ) : {HTTP::Request, SignatureVersion4::Signature}
          target = request_target(bucket, key)
          headers["Host"] = target.host_header
          headers["X-Amz-Date"] = SignatureVersion4.long_date(signed_at)
          headers["X-Amz-Content-Sha256"] = payload_hash

          signature = @signer.sign(http_method, target.encoded_path, [] of {String, String}, headers, payload_hash, signed_at)
          headers["Authorization"] = signature.authorization_header
          {HTTP::Request.new(http_method, target.encoded_path, headers, body), signature}
        end

        # :nodoc:
        def self.parse_endpoint(endpoint_url : String) : URI
          uri = URI.parse(endpoint_url)
          unless uri.host.presence && {"http", "https"}.includes?(uri.scheme)
            raise ArgumentError.new("S3 endpoint must be an absolute http(s) URL, got #{endpoint_url.inspect}")
          end
          uri
        end

        # :nodoc:
        def self.default_addressing_style(endpoint_option : String?, endpoint_url : URI) : AddressingStyle
          return AddressingStyle::BucketInHostName if endpoint_option.nil?
          return AddressingStyle::BucketInHostName if endpoint_url.host.to_s.ends_with?(SPACES_HOST_SUFFIX)
          AddressingStyle::BucketInPath
        end

        private def perform(
          http_method : String,
          bucket : String,
          key : String,
          headers : HTTP::Headers,
          body : Bytes | IO?,
          payload_hash : String = SignatureVersion4::EMPTY_PAYLOAD_HASH,
          & : HTTP::Client::Response -> T
        ) : T forall T
          request, _signature = sign_payload(http_method, bucket, key, headers, body, payload_hash)
          connect_host = request_target(bucket, key).connect_host

          http_client = HTTP::Client.new(connect_host, @endpoint_url.port, tls: @endpoint_url.scheme == "https")
          # Object bytes must arrive exactly as stored, so a gzip object is
          # never decoded on the way through.
          http_client.compress = false
          http_client.connect_timeout = CONNECT_TIMEOUT
          http_client.read_timeout = READ_TIMEOUT
          http_client.write_timeout = WRITE_TIMEOUT
          begin
            http_client.exec(request) do |response|
              raise_unless_successful(http_method, request.resource, response)
              yield response
            end
          ensure
            http_client.close
          end
        end

        # RFC 9110 token characters. `HTTP::Headers` checks values, not names,
        # so a configured name holding CR or LF would add header lines on the
        # wire.
        HEADER_NAME_TOKEN = /\A[!#$%&'*+\-.^_`|~0-9A-Za-z]+\z/

        private def ensure_header_name_is_a_token(header_name : String) : Nil
          unless header_name.matches?(HEADER_NAME_TOKEN)
            raise ArgumentError.new("invalid HTTP header name #{header_name.inspect}")
          end
        end

        private def raise_unless_successful(http_method : String, resource : String, response : HTTP::Client::Response) : Nil
          return if response.success?

          response_body = String.build do |io|
            if body_io = response.body_io?
              IO.copy(body_io, io, ERROR_BODY_LIMIT_BYTES)
            else
              IO.copy(IO::Memory.new(response.body?.to_s), io, ERROR_BODY_LIMIT_BYTES)
            end
          end
          raise UnexpectedResponseError.new(http_method, resource, response.status_code.to_u16, response_body.strip)
        end

        private def request_target(bucket : String, key : String) : RequestTarget
          endpoint_host = @endpoint_url.host.to_s
          base_path = @endpoint_url.path.rstrip('/')
          encoded_key = SignatureVersion4.uri_encode(key, keep_slashes: true)

          if @addressing_style.bucket_in_host_name?
            connect_host = "#{bucket}.#{endpoint_host}"
            RequestTarget.new(with_port(connect_host), connect_host, "#{base_path}/#{encoded_key}")
          else
            RequestTarget.new(with_port(endpoint_host), endpoint_host, "#{base_path}/#{SignatureVersion4.uri_encode(bucket)}/#{encoded_key}")
          end
        end

        # Appends the endpoint's port when it is not the scheme's default,
        # because SigV4 signs the `Host` header exactly as sent.
        private def with_port(host : String) : String
          port = @endpoint_url.port
          return host if port.nil? || port == URI.default_port(@endpoint_url.scheme.to_s)
          "#{host}:#{port}"
        end
      end
    end
  end
end
