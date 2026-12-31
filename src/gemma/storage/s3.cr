require "beryl/crypto"
require "digest/io_digest"

require "./base"
require "../content_disposition"
require "./s3/*"

module Gemma
  module Storage
    # Stores files in an S3-compatible bucket_name: AWS S3, DigitalOcean Spaces,
    # MinIO. It talks to the service through `Gemma::Storage::S3::Client`,
    # which signs requests with AWS Signature Version 4 and needs no XML
    # library.
    #
    # ```
    # client = Gemma::Storage::S3::Client.new("nyc3", "key", "secret",
    #   endpoint_url: "https://nyc3.digitaloceanspaces.com")
    # storage = Gemma::Storage::S3.new(bucket_name: "my-bucket", client: client, key_prefix: "uploads")
    # ```
    class S3 < Storage::Base
      DEFAULT_URL_EXPIRY                     = 1.day
      DEFAULT_MAXIMUM_DOWNLOAD_SIZE_IN_BYTES = 5_u64 * 1024 * 1024 * 1024

      getter maximum_download_size_in_bytes : UInt64

      getter bucket_name : String
      getter client : Client
      getter? are_files_public : Bool

      # Initializes a storage for uploading to S3.
      #
      # :bucket_name
      # : (Required). Name of the S3 bucket.
      #
      # :client
      # : (Required). A `Gemma::Storage::S3::Client` holding the region,
      #   credentials, endpoint and addressing style.
      #
      # :key_prefix
      # : "Directory" inside the bucket to store files into.
      #
      # :headers_sent_with_each_upload
      # : Additional headers sent with every upload, e.g. `{"x-amz-acl" => "private"}`.
      #
      # :maximum_download_size_in_bytes
      # : Limits one GET to 5 GiB by default. Larger responses raise
      #   `Gemma::FileExceedsMaximumSizeError` before the excess byte is written.
      #
      # :are_files_public
      # : Uploads objects with public-read access and returns plain object URLs.
      #
      def initialize(
        @bucket_name : String,
        @client : Client,
        @key_prefix : String? = nil,
        @headers_sent_with_each_upload : Hash(String, String) = Hash(String, String).new,
        @are_files_public : Bool = false,
        @maximum_download_size_in_bytes : UInt64 = DEFAULT_MAXIMUM_DOWNLOAD_SIZE_IN_BYTES,
      )
      end

      # Serves only browser-safe image signatures inline. Client metadata
      # and configured headers cannot change the decision.
      #
      # SigV4 signs a hash of the payload, so the body is first spooled to a
      # temporary file while it is hashed, then streamed from that file. The
      # PUT starts only after *file_contents* is fully read, so an upload that fails
      # while reading (`Gemma::FileExceedsMaximumSizeError`, say) writes nothing, and memory
      # use stays flat whatever the file's size.
      def write_file(file_contents : IO, storage_location : String, metadata : FileMetadata = FileMetadata.new) : Nil
        validate_storage_location(storage_location)
        headers = @headers_sent_with_each_upload.dup
        headers["x-amz-acl"] = "public-read" if are_files_public?
        spool = File.tempfile("gemma-s3-upload")
        begin
          digest = Beryl::Crypto::V1::SHA256.new
          hashing_writer = IO::Digest.new(spool, digest, mode: IO::Digest::DigestMode::Write)
          size = IO.copy(file_contents, hashing_writer).to_u64
          spool.flush
          spool.rewind
          # Twelve bytes cover every inline signature, even for direct writes.
          first_bytes = Gemma.read_first_bytes_of(spool, 12)
          spool.rewind
          set_download_headers(headers, first_bytes, metadata.original_filename)
          client.put_object(bucket_name, object_key_for(storage_location), spool, size, digest.final.hexstring, headers)
        ensure
          Gemma.remove_temporary_file(spool)
        end
        nil
      end

      # Returns the whole object as a file opened for reading at position 0.
      # The object is spooled to an unlinked temporary file, so memory use
      # stays flat whatever its size and the bytes vanish when the caller
      # closes the IO. The HTTP connection is already closed.
      # Raises `Gemma::FileNotFoundInStorageError` when the object does not exist.
      def open_file_for_reading(storage_location : String) : IO
        spool = File.tempfile("gemma-s3-download")
        begin
          client.get_object(bucket_name, object_key_for(storage_location)) do |response|
            body = response.body_io? || IO::Memory.new(response.body)
            IO.copy(SizeLimitedIO.new(body, maximum_download_size_in_bytes), spool)
          end
          spool.flush
          spool.rewind
          # The open descriptor keeps the bytes readable until the caller closes it.
          spool.delete
          spool
        rescue error
          Gemma.remove_temporary_file(spool)
          raise error
        end
      rescue error : UnexpectedResponseError
        raise error unless error.status_code == 404
        raise Gemma::FileNotFoundInStorageError.new("file #{storage_location.inspect} not found on storage: #{error.message}", cause: error)
      end

      # Returns the plain address for a public object or a signed GET URL
      # for a private object. Pass `expires_in:` (a
      # `Time::Span`, or a number of seconds as an integer or float) to change
      # the default of one day. Raises `ArgumentError` for any other value.
      def url_of_file_at(storage_location : String, **options) : String
        key = object_key_for(storage_location)
        return client.public_url_for_object(bucket_name, key) if are_files_public?
        client.presigned_url(bucket_name, key, expires_in: url_expiry(options[:expires_in]?))
      end

      # Returns true if the file exists on S3. S3 answers 403 instead of 404
      # for a missing object when the credentials may not list the bucket, so
      # both mean "does not exist"; any other failure raises `UnexpectedResponseError`.
      def does_file_exist_at?(storage_location : String) : Bool
        client.head_object(bucket_name, object_key_for(storage_location))
        true
      rescue error : UnexpectedResponseError
        raise error unless {403, 404}.includes?(error.status_code)
        false
      end

      # Deletes the file.
      def delete_file_at(storage_location : String) : Nil
        client.delete_object(bucket_name, object_key_for(storage_location))
        nil
      end

      # Returns object key with potential key_prefix.
      def object_key_for(storage_location : String) : String
        validate_storage_location(storage_location)
        @key_prefix ? [@key_prefix, storage_location].join("/") : storage_location
      end

      private def set_download_headers(headers : Hash(String, String), first_bytes : Bytes, filename : String?) : Nil
        mime_type = FileTypeDetection::DetectMimeTypeFromFirstBytes.mime_type(first_bytes)
        if mime_type && {"image/png", "image/jpeg", "image/gif", "image/webp"}.includes?(mime_type)
          set_header(headers, "Content-Type", mime_type)
          set_header(headers, "Content-Disposition", ContentDisposition.header_to_show_in_browser(filename))
        else
          set_header(headers, "Content-Type", "application/octet-stream")
          set_header(headers, "Content-Disposition", ContentDisposition.header_to_download(filename))
        end
      end

      # Sets *header_name*, dropping any configured header that differs only
      # in case, so the request never carries two values.
      private def set_header(headers : Hash(String, String), header_name : String, value : String) : Nil
        headers.reject! { |existing_name, _| existing_name.compare(header_name, case_insensitive: true) == 0 }
        headers[header_name] = value
      end

      # The default applies only when `expires_in` is omitted. A
      # `Time::Span`, an integer or a finite float number of seconds is
      # used as given (the signer then checks S3's 1 second to 7 day range);
      # anything else raises `ArgumentError` rather than silently signing a
      # URL for a day.
      private def url_expiry(requested_expiry) : Time::Span
        if requested_expiry.nil?
          DEFAULT_URL_EXPIRY
        elsif requested_expiry.is_a?(Time::Span)
          requested_expiry
        elsif requested_expiry.is_a?(Int) || requested_expiry.is_a?(Float)
          maximum = SignatureVersion4::MAXIMUM_PRESIGNED_EXPIRY_SECONDS
          unless 1 <= requested_expiry <= maximum
            raise ArgumentError.new("expires_in must be 1 to #{maximum} seconds, got #{requested_expiry}")
          end
          requested_expiry.seconds
        else
          raise ArgumentError.new("expires_in must be a Time::Span or a number of seconds, got #{requested_expiry.inspect}")
        end
      end
    end
  end
end
