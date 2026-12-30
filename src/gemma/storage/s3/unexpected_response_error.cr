require "../../error"

module Gemma
  module Storage
    class S3 < Storage::Base
      # Raised when an S3-compatible service answers with a status outside
      # 2xx. It carries the status code and the raw response body (S3 error
      # bodies are short XML documents), which is enough to diagnose the
      # failure without parsing XML.
      class UnexpectedResponseError < Gemma::Error
        getter http_method : String
        getter requested_resource : String
        getter status_code : UInt16
        getter response_body : String

        def initialize(@http_method : String, @requested_resource : String, @status_code : UInt16, @response_body : String)
          body_text = @response_body.empty? ? "(empty body)" : @response_body
          super("S3 #{@http_method} #{@requested_resource} failed with HTTP #{@status_code}: #{body_text}")
        end
      end
    end
  end
end
