# Compatibility through the 0.x series. Remove in 1.0.0.
module Gemma
  @[Deprecated("Use `UploaderFeatures` instead")]
  alias Plugins = UploaderFeatures
  @[Deprecated("Use `FileTypeDetection` instead")]
  alias Analyzers = FileTypeDetection
  @[Deprecated("Use `ReplayFirstBytesThenRestIO` instead")]
  alias ReplayIO = ReplayFirstBytesThenRestIO

  class ReplayFirstBytesThenRestIO
    @[Deprecated("Use `first_bytes_of_file:` instead")]
    def self.new(*, prefix : Bytes, source : IO)
      new(prefix, source)
    end
  end

  module FileTypeDetection
    @[Deprecated("Use `DetectMimeTypeFromFirstBytes` instead")]
    alias MagicBytes = DetectMimeTypeFromFirstBytes
    @[Deprecated("Use `ReadDimensionsFromImageHeader` instead")]
    alias ImageDimensions = ReadDimensionsFromImageHeader
    @[Deprecated("Use `LIST_OF_MIME_TYPES_A_BROWSER_WOULD_RUN` instead")]
    ACTIVE_CONTENT_TYPES = LIST_OF_MIME_TYPES_A_BROWSER_WOULD_RUN
  end

  module ContentDisposition
    @[Deprecated("Use `header_to_show_in_browser` instead")]
    def self.inline(filename : String? = nil)
      header_to_show_in_browser(filename)
    end

    @[Deprecated("Use `header_to_download` instead")]
    def self.attachment(filename : String? = nil)
      header_to_download(filename)
    end

    @[Deprecated("Use `build_header` instead")]
    def self.build(disposition : Disposition, filename : String? = nil)
      build_header(disposition, filename)
    end
  end

  module Filename
    @[Deprecated("Use `remove_unsafe_characters_from` instead")]
    def self.sanitize(filename : String?)
      remove_unsafe_characters_from(filename)
    end
  end

  module UploaderFeatures
    @[Deprecated("Use `DetectMimeTypeWithChosenTool` instead")]
    alias DetermineMimeType = DetectMimeTypeWithChosenTool

    module DetectMimeTypeWithChosenTool
      @[Deprecated("Use `MimeTypeTool` instead")]
      alias Tools = MimeTypeTool

      module ClassMethods
        # :nodoc:
        def selected_mime_type_tool : MimeTypeTool
          {% if @type.class.methods.any? { |candidate| candidate.name == "mime_type_tool" } && !@type.class.methods.any? { |candidate| candidate.name == "tool_used_to_detect_mime_type" } %}
            mime_type_tool
          {% else %}
            tool_used_to_detect_mime_type
          {% end %}
        end

        @[Deprecated("Use `tool_used_to_detect_mime_type` instead")]
        def mime_type_tool
          tool_used_to_detect_mime_type
        end

        @[Deprecated("Use `detect_mime_type_of` instead")]
        def determine_mime_type(io : IO)
          detect_mime_type_of(io)
        end

        @[Deprecated("Use `DetectMimeType.new(...).perform` instead")]
        def mime_type_analyzer
          ReaderBeforeVersion08.new(selected_mime_type_tool)
        end
      end

      @[Deprecated("Use `DetectMimeType` instead")]
      alias MimeTypeAnalyzer = ReaderBeforeVersion08

      class ReaderBeforeVersion08
        def initialize(@tool : MimeTypeTool)
        end

        @[Deprecated("Use `DetectMimeType.new(...).perform` instead")]
        def call(prefix : Bytes, metadata : FileMetadata)
          DetectMimeType.new(@tool, prefix, metadata).perform
        end
      end
    end

    @[Deprecated("Use `RecordImageDimensions` instead")]
    alias StoreDimensions = RecordImageDimensions

    module RecordImageDimensions
      @[Deprecated("Use `DimensionsTool` instead")]
      alias Tools = DimensionsTool

      module ClassMethods
        # :nodoc:
        def selected_dimensions_tool : DimensionsTool
          {% if @type.class.methods.any? { |candidate| candidate.name == "dimensions_tool" } && !@type.class.methods.any? { |candidate| candidate.name == "tool_used_to_read_dimensions" } %}
            dimensions_tool
          {% else %}
            tool_used_to_read_dimensions
          {% end %}
        end

        @[Deprecated("Use `tool_used_to_read_dimensions` instead")]
        def dimensions_tool
          tool_used_to_read_dimensions
        end

        @[Deprecated("Use `read_dimensions_in_pixels_of` instead")]
        def extract_dimensions(io : IO)
          read_dimensions_in_pixels_of(io)
        end

        @[Deprecated("Use `ReadImageDimensions.new(...).perform` instead")]
        def dimensions_analyzer
          ReaderBeforeVersion08.new(selected_dimensions_tool)
        end
      end

      @[Deprecated("Use `ReadImageDimensions` instead")]
      alias DimensionsAnalyzer = ReaderBeforeVersion08

      class ReaderBeforeVersion08
        def initialize(@tool : DimensionsTool)
        end

        @[Deprecated("Use `ReadImageDimensions.new(...).perform` instead")]
        def call(prefix : Bytes)
          ReadImageDimensions.new(@tool, prefix).perform
        end
      end

      @[Deprecated("Use `ReadImageDimensionsWithIdentifyCommand` instead")]
      alias IdentifyAnalyzer = ReadImageDimensionsWithIdentifyCommand

      class ReadImageDimensionsWithIdentifyCommand
        @[Deprecated("Use `perform` instead")]
        def dimensions
          perform
        end
      end
    end

    @[Deprecated("Use `read_custom_metadata_from` instead")]
    module AddMetadata
      macro included
      {% raise "Use read_custom_metadata_from instead" %}
      end
    end

    @[Deprecated("Use `FileAttachment.load_from_database_column` instead")]
    module Column
      macro included
      {% raise "Use FileAttachment.load_from_database_column instead" %}
      end
    end
  end
end
