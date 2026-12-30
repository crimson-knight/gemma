# Compatibility through the 0.x series. Remove in 1.0.0.
module Gemma
  module Grant
    @[Deprecated("Use `AttachedFileValidationRules` instead")]
    alias AttachmentValidators = AttachedFileValidationRules

    module AttachedFileValidationRules
      @[Deprecated("Use `list_of_files_held_by` instead")]
      def self.files(value : (Gemma::StoredFile | Array(Gemma::StoredFile))?) : Array(Gemma::StoredFile)
        list_of_files_held_by(value)
      end

      @[Deprecated("Use `list_of_mime_type_patterns_from` instead")]
      def self.patterns(pattern : String | Enumerable(String)) : Array(String)
        list_of_mime_type_patterns_from(pattern)
      end

      @[Deprecated("Use `does_mime_type_match_pattern?` instead")]
      def self.type_matches?(mime_type : String, pattern : String) : Bool
        does_mime_type_match_pattern?(mime_type, pattern)
      end

      @[Deprecated("Use `validates_attached_file_presence_of` instead")]
      macro validates_attachment_presence_of(name, message = nil, **options)
        validates_attached_file_presence_of({{ name }}, message: {{ message }}, {{ options.double_splat }})
      end

      @[Deprecated("Use `validates_attached_file_presence_of` instead")]
      macro validate_presence_of(name, message = nil, **options)
        validates_attached_file_presence_of({{ name }}, message: {{ message }}, {{ options.double_splat }})
      end

      @[Deprecated("Use `validates_attached_file_size_of with maximum_size_in_bytes:, minimum_size_in_bytes:` instead")]
      macro validates_attachment_size_of(name, maximum = nil, minimum = nil, message = nil, **options)
        validates_attached_file_size_of({{ name }}, maximum_size_in_bytes: {{ maximum }}, minimum_size_in_bytes: {{ minimum }}, message: {{ message }}, {{ options.double_splat }})
      end

      @[Deprecated("Use `validates_attached_file_size_of with maximum_size_in_bytes:, minimum_size_in_bytes:` instead")]
      macro validate_file_size_of(name, maximum = nil, minimum = nil, message = nil, **options)
        validates_attached_file_size_of({{ name }}, maximum_size_in_bytes: {{ maximum }}, minimum_size_in_bytes: {{ minimum }}, message: {{ message }}, {{ options.double_splat }})
      end

      @[Deprecated("Use `validates_attached_file_type_of with list_of_accepted_mime_types:, list_of_rejected_mime_types:` instead")]
      macro validates_attachment_type_of(name, accept = nil, reject = nil, message = nil, **options)
        validates_attached_file_type_of({{ name }}, list_of_accepted_mime_types: {{ accept }}, list_of_rejected_mime_types: {{ reject }}, message: {{ message }}, {{ options.double_splat }})
      end

      @[Deprecated("Use `validates_attached_file_type_of with list_of_accepted_mime_types:, list_of_rejected_mime_types:` instead")]
      macro validate_content_type_of(name, accept = nil, reject = nil, message = nil, **options)
        validates_attached_file_type_of({{ name }}, list_of_accepted_mime_types: {{ accept }}, list_of_rejected_mime_types: {{ reject }}, message: {{ message }}, {{ options.double_splat }})
      end

      @[Deprecated("Use `validates_attached_file_dimensions_of with width_in_pixels:, height_in_pixels:` instead")]
      macro validates_attachment_dimensions_of(name, width = nil, height = nil, message = nil, **options)
        validates_attached_file_dimensions_of({{ name }}, width_in_pixels: {{ width }}, height_in_pixels: {{ height }}, message: {{ message }}, {{ options.double_splat }})
      end

      @[Deprecated("Use `validates_attached_file_dimensions_of with width_in_pixels:, height_in_pixels:` instead")]
      macro validate_dimensions_of(name, width = nil, height = nil, message = nil, **options)
        validates_attached_file_dimensions_of({{ name }}, width_in_pixels: {{ width }}, height_in_pixels: {{ height }}, message: {{ message }}, {{ options.double_splat }})
      end

      @[Deprecated("Use `validates_attached_file_count_of with maximum_number_of_files:, minimum_number_of_files:` instead")]
      macro validates_attachment_count_of(name, maximum = nil, minimum = nil, message = nil, **options)
        validates_attached_file_count_of({{ name }}, maximum_number_of_files: {{ maximum }}, minimum_number_of_files: {{ minimum }}, message: {{ message }}, {{ options.double_splat }})
      end

      @[Deprecated("Use `validates_attached_file_count_of with maximum_number_of_files:, minimum_number_of_files:` instead")]
      macro validate_collection_size_of(name, maximum = nil, minimum = nil, message = nil, **options)
        validates_attached_file_count_of({{ name }}, maximum_number_of_files: {{ maximum }}, minimum_number_of_files: {{ minimum }}, message: {{ message }}, {{ options.double_splat }})
      end
    end
  end
end
