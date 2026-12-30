module Gemma
  module Grant
    # Attachment validations, registered through Grant's own validation
    # rules, so they take Grant's options (`on:`, `if:`, `unless:`,
    # `strict:`) and appear in `errors` like any other rule.
    #
    # ```
    # class User < Grant::Base
    #   include Gemma::Grant::ModelWithAttachedFiles
    #   include Gemma::Grant::AttachedFileValidationRules
    #
    #   column id : Int64, primary: true
    #   has_one_attached_file :avatar
    #
    #   validates_attached_file_presence_of :avatar
    #   validates_attached_file_size_of :avatar, maximum_size_in_bytes: 5_000_000_u64
    #   validates_attached_file_type_of :avatar, list_of_accepted_mime_types: ["image/png", "image/jpeg"]
    #   validates_attached_file_dimensions_of :avatar, width_in_pixels: 10..4000, height_in_pixels: 10..4000
    # end
    # ```
    #
    # A file whose size, type or dimensions Gemma could not read fails the
    # rule that needs them. On a `has_many_attached_files` list each rule checks
    # every file.
    module AttachedFileValidationRules
      # Every file *value* holds: none, one, or a list.
      # :nodoc:
      def self.list_of_files_held_by(value : Gemma::StoredFile?) : Array(Gemma::StoredFile)
        value ? [value] : [] of Gemma::StoredFile
      end

      # :nodoc:
      def self.list_of_files_held_by(value : Array(Gemma::StoredFile)) : Array(Gemma::StoredFile)
        value
      end

      # The list_of_mime_type_patterns_from an `list_of_accepted_mime_types:`/`list_of_rejected_mime_types:` option names: one, or a list.
      # :nodoc:
      def self.list_of_mime_type_patterns_from(pattern : String) : Array(String)
        [pattern]
      end

      # :nodoc:
      def self.list_of_mime_type_patterns_from(list_of_patterns : Enumerable(String)) : Array(String)
        list_of_patterns.to_a
      end

      # Whether *mime_type* matches *pattern*: an exact type, or `type/*`.
      # :nodoc:
      def self.does_mime_type_match_pattern?(mime_type : String, pattern : String) : Bool
        if pattern.ends_with?("/*")
          mime_type.starts_with?(pattern.rchop('*'))
        else
          mime_type == pattern
        end
      end

      # The attachment must be present (for a list: not empty).
      macro validates_attached_file_presence_of(attachment_name, message = nil, **options)
        __rule({{ attachment_name }}, {{ message }} || "must be attached", :blank, kind: :presence, rule_read_value: false, {{ options.double_splat }}) do
          value = record._gemma_files_for_{{ attachment_name.id }}
          !Gemma::Grant::AttachedFileValidationRules.list_of_files_held_by(value).empty?
        end
      end

      # Each file's size, in bytes, must be within *minimum_size_in_bytes* and *maximum_size_in_bytes*.
      macro validates_attached_file_size_of(attachment_name, maximum_size_in_bytes = nil, minimum_size_in_bytes = nil, message = nil, **options)
        {% if maximum_size_in_bytes %}
          __rule({{ attachment_name }}, {{ message }} || "is too large (maximum is #{{{ maximum_size_in_bytes }}} bytes)", :too_large, rule_read_value: false, {{ options.double_splat }}) do
            value = record._gemma_files_for_{{ attachment_name.id }}
            Gemma::Grant::AttachedFileValidationRules.list_of_files_held_by(value).all? do |file|
              size = file.size_in_bytes
              !size.nil? && size <= {{ maximum_size_in_bytes }}
            end
          end
        {% end %}
        {% if minimum_size_in_bytes %}
          __rule({{ attachment_name }}, {{ message }} || "is too small (minimum is #{{{ minimum_size_in_bytes }}} bytes)", :too_small, rule_read_value: false, {{ options.double_splat }}) do
            value = record._gemma_files_for_{{ attachment_name.id }}
            Gemma::Grant::AttachedFileValidationRules.list_of_files_held_by(value).all? do |file|
              size = file.size_in_bytes
              !size.nil? && size >= {{ minimum_size_in_bytes }}
            end
          end
        {% end %}
      end

      # Each file's detected MIME type must match one of *list_of_accepted_mime_types* and none
      # of *list_of_rejected_mime_types* (`"image/png"`, or `"image/*"`).
      macro validates_attached_file_type_of(attachment_name, list_of_accepted_mime_types = nil, list_of_rejected_mime_types = nil, message = nil, **options)
        {% if list_of_accepted_mime_types %}
          __rule({{ attachment_name }}, {{ message }} || "has an invalid content type", :invalid_type, rule_read_value: false, {{ options.double_splat }}) do
            value = record._gemma_files_for_{{ attachment_name.id }}
            Gemma::Grant::AttachedFileValidationRules.list_of_files_held_by(value).all? do |file|
              mime_type = file.mime_type
              !mime_type.nil? && Gemma::Grant::AttachedFileValidationRules.list_of_mime_type_patterns_from({{ list_of_accepted_mime_types }}).any? { |pattern| Gemma::Grant::AttachedFileValidationRules.does_mime_type_match_pattern?(mime_type, pattern) }
            end
          end
        {% end %}
        {% if list_of_rejected_mime_types %}
          __rule({{ attachment_name }}, {{ message }} || "has a forbidden content type", :forbidden_type, rule_read_value: false, {{ options.double_splat }}) do
            value = record._gemma_files_for_{{ attachment_name.id }}
            Gemma::Grant::AttachedFileValidationRules.list_of_files_held_by(value).all? do |file|
              mime_type = file.mime_type
              !mime_type.nil? && Gemma::Grant::AttachedFileValidationRules.list_of_mime_type_patterns_from({{ list_of_rejected_mime_types }}).none? { |pattern| Gemma::Grant::AttachedFileValidationRules.does_mime_type_match_pattern?(mime_type, pattern) }
            end
          end
        {% end %}
      end

      # Each image's width_in_pixels and height_in_pixels must equal, or fall in, *width_in_pixels* and
      # *height_in_pixels* (a UInt32 or a Range). Needs `Gemma::UploaderFeatures::RecordImageDimensions`.
      macro validates_attached_file_dimensions_of(attachment_name, width_in_pixels = nil, height_in_pixels = nil, message = nil, **options)
        {% if width_in_pixels %}
          __rule({{ attachment_name }}, {{ message }} || "has an invalid width (must be #{{{ width_in_pixels }}} pixels)", :invalid_width, rule_read_value: false, {{ options.double_splat }}) do
            value = record._gemma_files_for_{{ attachment_name.id }}
            Gemma::Grant::AttachedFileValidationRules.list_of_files_held_by(value).all? do |file|
              actual = file.width_in_pixels
              !actual.nil? && ({{ width_in_pixels }} === actual)
            end
          end
        {% end %}
        {% if height_in_pixels %}
          __rule({{ attachment_name }}, {{ message }} || "has an invalid height (must be #{{{ height_in_pixels }}} pixels)", :invalid_height, rule_read_value: false, {{ options.double_splat }}) do
            value = record._gemma_files_for_{{ attachment_name.id }}
            Gemma::Grant::AttachedFileValidationRules.list_of_files_held_by(value).all? do |file|
              actual = file.height_in_pixels
              !actual.nil? && ({{ height_in_pixels }} === actual)
            end
          end
        {% end %}
      end

      # A `has_many_attached_files` list must hold at least *minimum_number_of_files* and at most
      # *maximum_number_of_files* files.
      macro validates_attached_file_count_of(attachment_name, maximum_number_of_files = nil, minimum_number_of_files = nil, message = nil, **options)
        {% if maximum_number_of_files %}
          __rule({{ attachment_name }}, {{ message }} || "has too many files (maximum is #{{{ maximum_number_of_files }}})", :too_long, rule_read_value: false, {{ options.double_splat }}) do
            value = record._gemma_files_for_{{ attachment_name.id }}
            Gemma::Grant::AttachedFileValidationRules.list_of_files_held_by(value).size <= {{ maximum_number_of_files }}
          end
        {% end %}
        {% if minimum_number_of_files %}
          __rule({{ attachment_name }}, {{ message }} || "has too few files (minimum is #{{{ minimum_number_of_files }}})", :too_short, rule_read_value: false, {{ options.double_splat }}) do
            value = record._gemma_files_for_{{ attachment_name.id }}
            Gemma::Grant::AttachedFileValidationRules.list_of_files_held_by(value).size >= {{ minimum_number_of_files }}
          end
        {% end %}
      end
    end
  end
end
