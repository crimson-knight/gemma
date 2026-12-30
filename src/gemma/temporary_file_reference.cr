require "json"

module Gemma
  # A client's claim that it holds a file Gemma cached earlier: the JSON a
  # form sends back (`{"id": "...", "storage_key": "temporary", "metadata": {...}}`)
  # so a re-rendered form does not upload the file again.
  #
  # It is untrusted input. Only the location, the storage key and the original
  # filename are read from it; `Gemma::FileAttachment#attach_temporary_file_from_reference` then checks
  # that the location is one the cache could have issued, that the file exists in
  # the cache, and reads size and MIME type from the stored bytes.
  struct TemporaryFileReference
    include JSON::Serializable

    # The part of the client's metadata Gemma keeps.
    struct MetadataGivenByClient
      include JSON::Serializable

      @[JSON::Field(key: "filename")]
      getter original_filename : String? = nil

      def initialize(@original_filename : String? = nil)
      end
    end

    @[JSON::Field(key: "id")]
    getter storage_location : String
    @[JSON::Field(key: "storage_key")]
    getter storage_name : String
    getter metadata : MetadataGivenByClient = MetadataGivenByClient.new

    def initialize(@storage_location : String, @storage_name : String, @metadata : MetadataGivenByClient = MetadataGivenByClient.new)
      after_initialize
    end

    private def after_initialize : Nil
      @storage_name = Settings.canonical_storage_name(@storage_name)
    end

    # Parses *json*, raising `Gemma::FileNotInTemporaryStorageError` when it is not a reference.
    def self.parse_untrusted_json(json : String) : TemporaryFileReference
      from_json(json)
    rescue error : JSON::Error
      raise FileNotInTemporaryStorageError.new("expected a cached file reference", cause: error)
    end

    # Returns whether *storage_location* has the shape of a location Gemma generates:
    # "/"-separated segments of letters, digits, `_`, `-` and `.`, none
    # starting with a dot, so no segment can be `.` or `..`.
    # The public API spells the storage question in full.
    # ameba:disable Naming/PredicateName
    def self.is_valid_storage_location?(storage_location : String) : Bool
      return false if storage_location.empty? || storage_location.bytesize > 1024

      storage_location.split('/').all? { |segment| segment.matches?(/\A[A-Za-z0-9_\-][A-Za-z0-9_.\-]*\z/) }
    end
  end
end
