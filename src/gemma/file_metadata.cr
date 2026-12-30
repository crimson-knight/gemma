require "json"
require "yaml"

module Gemma
  # What Gemma knows about a stored file. Gemma reads `size_in_bytes`, `mime_type`,
  # `width_in_pixels` and `height_in_pixels` from the file's bytes; `original_filename` is the client's
  # original name (sanitized); `custom_metadata` holds an app's custom fields.
  #
  # The JSON shape is the one Gemma has always stored: one flat object, with
  # custom fields next to the built-in ones:
  #
  # ```json
  # {"filename": "a.png", "size": 753, "mime_type": "image/png", "width": 300, "height": 300, "custom": "value"}
  # ```
  #
  # Rows written by Gemma 0.6 load unchanged: a number written as a string
  # (`"size": "50"`) is read as a number, a custom number becomes its string
  # form in `custom_metadata`, and `null` fields are skipped.
  struct FileMetadata
    property original_filename : String?
    property size_in_bytes : UInt64?
    property mime_type : String?
    property width_in_pixels : UInt32?
    property height_in_pixels : UInt32?
    property custom_metadata : Hash(String, String)

    LIST_OF_KEYS_READ_FROM_THE_FILE = {"filename", "size", "mime_type", "width", "height"}

    def initialize(@original_filename : String? = nil, size_in_bytes : (Int64 | UInt64)? = nil, @mime_type : String? = nil, width_in_pixels : (Int32 | UInt32)? = nil, height_in_pixels : (Int32 | UInt32)? = nil, @custom_metadata : Hash(String, String) = Hash(String, String).new)
      @size_in_bytes = size_in_bytes.try(&.to_u64)
      @width_in_pixels = width_in_pixels.try(&.to_u32)
      @height_in_pixels = height_in_pixels.try(&.to_u32)
    end

    def self.new(pull : JSON::PullParser)
      metadata = new
      pull.read_object do |key|
        case key
        when "filename"  then metadata.original_filename = read_string?(pull)
        when "size"      then metadata.size_in_bytes = read_integer?(pull)
        when "mime_type" then metadata.mime_type = read_string?(pull)
        when "width"     then metadata.width_in_pixels = read_dimension?(pull)
        when "height"    then metadata.height_in_pixels = read_dimension?(pull)
        else
          if value = read_string?(pull)
            metadata.custom_metadata[key] = value
          end
        end
      end
      metadata
    end

    def to_json(json : JSON::Builder) : Nil
      json.object do
        json.field "filename", original_filename
        json.field "size", size_in_bytes
        json.field "mime_type", mime_type
        json.field "width", width_in_pixels if width_in_pixels
        json.field "height", height_in_pixels if height_in_pixels
        custom_metadata.each do |key, value|
          json.field key, value unless LIST_OF_KEYS_READ_FROM_THE_FILE.includes?(key)
        end
      end
    end

    # The same flat shape as the JSON, for models serialized to YAML.
    def to_yaml(yaml : YAML::Nodes::Builder) : Nil
      yaml.mapping do
        {"filename" => original_filename, "size" => size_in_bytes, "mime_type" => mime_type, "width" => width_in_pixels, "height" => height_in_pixels}.each do |key, value|
          next if value.nil?

          yaml.scalar key
          value.to_yaml(yaml)
        end
        custom_metadata.each do |key, value|
          next if LIST_OF_KEYS_READ_FROM_THE_FILE.includes?(key)

          yaml.scalar key
          yaml.scalar value
        end
      end
    end

    def self.new(context : YAML::ParseContext, node : YAML::Nodes::Node)
      unless node.is_a?(YAML::Nodes::Mapping)
        node.raise "Expected a mapping for Gemma::FileMetadata"
      end

      metadata = new
      node.nodes.each_slice(2) do |pair|
        key_node, value_node = pair[0], pair[1]?
        next unless key_node.is_a?(YAML::Nodes::Scalar) && value_node.is_a?(YAML::Nodes::Scalar)

        value = value_node.value
        next if YAML::Schema::Core.parse_null?(value_node)

        case key_node.value
        when "filename"  then metadata.original_filename = value
        when "size"      then metadata.size_in_bytes = value.to_u64?
        when "mime_type" then metadata.mime_type = value
        when "width"     then metadata.width_in_pixels = value.to_u32?
        when "height"    then metadata.height_in_pixels = value.to_u32?
        else                  metadata.custom_metadata[key_node.value] = value
        end
      end
      metadata
    end

    # Width and height_in_pixels together, when both are known.
    def dimensions_in_pixels : {UInt32, UInt32}?
      known_width = width_in_pixels
      known_height = height_in_pixels
      {known_width, known_height} if known_width && known_height
    end

    # Reads a string, or the text of a number or boolean; nil for null and
    # for nested values, which Gemma never writes.
    private def self.read_string?(pull : JSON::PullParser) : String?
      case pull.kind
      when .string? then pull.read_string
      when .int?, .float?
        # The number's own text, so a value past Int64 (Gemma 0.6 stored
        # UInt64) loads unchanged.
        pull.read_raw
      when .bool? then pull.read_bool.to_s
      else
        pull.skip
        nil
      end
    end

    # Reads a width_in_pixels or height_in_pixels: an integer that fits a `UInt32`, else nil.
    private def self.read_dimension?(pull : JSON::PullParser) : UInt32?
      value = read_integer?(pull)
      value.to_u32 if value && value <= UInt32::MAX
    end

    # Reads an integer, or a string holding one; nil for anything else.
    private def self.read_integer?(pull : JSON::PullParser) : UInt64?
      case pull.kind
      when .int?    then pull.read_raw.to_u64?
      when .string? then pull.read_string.to_u64?
      else
        pull.skip
        nil
      end
    end
  end
end
