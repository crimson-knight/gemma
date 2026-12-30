module Gemma
  module Storage
    class S3 < Storage::Base
      # How a bucket appears in request URLs.
      #
      # - `BucketInHostName`: the bucket is part of the host name,
      #   `https://<bucket>.<endpoint host>/<key>`. AWS recommends it, and
      #   DigitalOcean Spaces presigned URLs must use it.
      # - `BucketInPath`: the bucket is the first path segment,
      #   `https://<endpoint host>/<bucket>/<key>`. Use it for MinIO and other
      #   local endpoints, and for AWS buckets whose names contain dots.
      enum AddressingStyle
        BucketInHostName
        BucketInPath
        @[Deprecated("Use `BucketInHostName` instead")]
        VirtualHosted = BucketInHostName
        @[Deprecated("Use `BucketInPath` instead")]
        Path = BucketInPath
      end
    end
  end
end
