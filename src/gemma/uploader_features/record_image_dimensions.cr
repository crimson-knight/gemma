module Gemma
  module UploaderFeatures
    # Records image width and height in each upload's metadata
    # (`FileMetadata#width`, `FileMetadata#height`). Files that are not images, or
    # whose header the analyzer cannot read, are stored without dimensions.
    #
    # - `DimensionsTool::ImageHeader` (default): Gemma's header reader for PNG, GIF, JPEG,
    #   WebP and BMP, with no external command.
    # - `DimensionsTool::IdentifyCommand`: ImageMagick's `identify`, fed the upload's first
    #   bytes. Opt-in; it needs ImageMagick installed.
    #
    # ```
    # class AvatarUploader < Gemma::Uploader
    #   include Gemma::UploaderFeatures::RecordImageDimensions
    # end
    #
    # AvatarUploader.upload_to_storage_named("permanent", png).metadata.width_in_pixels # => 300
    # ```
    #
    # Choose `identify` by overriding `.tool_used_to_read_dimensions`:
    #
    # ```
    # class PosterUploader < Gemma::Uploader
    #   include Gemma::UploaderFeatures::RecordImageDimensions
    #
    #   def self.tool_used_to_read_dimensions : Gemma::UploaderFeatures::RecordImageDimensions::DimensionsTool
    #     Gemma::UploaderFeatures::RecordImageDimensions::DimensionsTool::IdentifyCommand
    #   end
    # end
    # ```
    module RecordImageDimensions
      enum DimensionsTool
        ImageHeader
        IdentifyCommand
        @[Deprecated("Use `ImageHeader` instead")]
        Header = ImageHeader
        @[Deprecated("Use `IdentifyCommand` instead")]
        Identify = IdentifyCommand
      end

      macro included
        extend Gemma::UploaderFeatures::RecordImageDimensions::ClassMethods
      end

      # :nodoc:
      module ClassMethods
        # The analyzer this uploader uses. Override it to choose another.
        def tool_used_to_read_dimensions : DimensionsTool
          DimensionsTool::ImageHeader
        end

        # Reads the dimensions of the image *file_contents* starts with, raising
        # `Gemma::FileAnalysisFailedError` when it has none. Reads the first
        # `Gemma::NUMBER_OF_BYTES_READ_TO_DETECT_THE_FILE_TYPE` of *file_contents* and does not rewind it.
        def read_dimensions_in_pixels_of(file_contents : IO) : {UInt32, UInt32}
          first_bytes_of_file = Gemma.read_first_bytes_of(file_contents, Gemma::NUMBER_OF_BYTES_READ_TO_DETECT_THE_FILE_TYPE)
          ReadImageDimensions.new(selected_dimensions_tool, first_bytes_of_file).perform || raise FileAnalysisFailedError.new("cannot read image dimensions")
        end
      end

      def read_metadata_from(first_bytes_of_file : Bytes, metadata : FileMetadata) : FileMetadata
        metadata = super
        if metadata.mime_type.try(&.starts_with?("image/"))
          if found = image_dimensions(first_bytes_of_file)
            metadata.width_in_pixels, metadata.height_in_pixels = found
          end
        end
        metadata
      end

      private def image_dimensions(first_bytes_of_file : Bytes) : {UInt32, UInt32}?
        ReadImageDimensions.new(self.class.selected_dimensions_tool, first_bytes_of_file).perform
      rescue error : FileAnalysisFailedError
        Log.warn(exception: error) { "stored an image without dimensions" }
        nil
      end

      # :nodoc:
      class ReadImageDimensions
        def initialize(@tool : DimensionsTool, @first_bytes_of_file : Bytes)
        end

        # Returns `{width, height}` for the image *first_bytes_of_file* starts with, or nil.
        def perform : {UInt32, UInt32}?
          first_bytes_of_file = @first_bytes_of_file
          if @tool.identify_command?
            ReadImageDimensionsWithIdentifyCommand.new(first_bytes_of_file).perform
          else
            FileTypeDetection::ReadDimensionsFromImageHeader.dimensions(first_bytes_of_file)
          end
        end
      end

      # Runs ImageMagick's `identify` on an image's first bytes.
      # :nodoc:
      class ReadImageDimensionsWithIdentifyCommand
        def initialize(@first_bytes_of_file : Bytes)
        end

        def perform : {UInt32, UInt32}
          output = identify("-format", "%[fx:w] %[fx:h]\n")
          first_frame = output.lines.first? || ""
          list_of_values = first_frame.split.map(&.to_u32?)
          width = list_of_values[0]?
          height = list_of_values[1]?
          unless width && height && width > 0 && height > 0
            raise FileAnalysisFailedError.new("identify printed #{output.inspect}, not a width and a height")
          end

          {width, height}
        end

        private def identify(*args : String) : String
          stdout = IO::Memory.new
          stderr = IO::Memory.new
          status = begin
            Process.run("identify",
              args: [*args, "-"],
              output: stdout,
              error: stderr,
              input: IO::Memory.new(@first_bytes_of_file, writable: false)
            )
          rescue error : File::NotFoundError
            raise FileAnalysisCommandNotInstalledError.new("ImageMagick's identify command is not installed", cause: error)
          end

          raise FileAnalysisFailedError.new("identify command failed: #{stderr}") unless status.success?

          stdout.to_s.strip
        end
      end
    end
  end
end
