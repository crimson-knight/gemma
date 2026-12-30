require "mime"

module Gemma
  module UploaderFeatures
    # Chooses how an uploader detects MIME types. Without this module an
    # uploader uses Gemma's built-in magic-byte sniffer (`MimeTypeTool::FirstBytesOfFile`).
    #
    # - `MimeTypeTool::FirstBytesOfFile`: the built-in sniffer.
    # - `MimeTypeTool::FileCommand`: the `file(1)` command, fed the upload's first bytes.
    #   Opt-in; it needs `file` installed.
    # - `MimeTypeTool::FilenameExtension`: the client filename's extension.
    # - `MimeTypeTool::ContentTypeDeclaredByClient`: the client's declared `Content-Type`.
    #
    # `FilenameExtension` and `ContentTypeDeclaredByClient` are the client's claims, so they are used only
    # when the sniffer cannot identify the bytes, and never for a type a
    # browser runs (HTML, XHTML, XML, SVG, JavaScript): such a claim gives
    # `application/octet-stream`.
    #
    # Include the module and choose the analyzer by overriding
    # `.tool_used_to_detect_mime_type`:
    #
    # ```
    # class DocumentUploader < Gemma::Uploader
    #   include Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool
    #
    #   def self.tool_used_to_detect_mime_type : Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool::MimeTypeTool
    #     Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool::MimeTypeTool::FileCommand
    #   end
    # end
    # ```
    module DetectMimeTypeWithChosenTool
      enum MimeTypeTool
        FirstBytesOfFile
        FileCommand
        FilenameExtension
        ContentTypeDeclaredByClient
        @[Deprecated("Use `FirstBytesOfFile` instead")]
        MagicBytes = FirstBytesOfFile
        @[Deprecated("Use `FileCommand` instead")]
        File = FileCommand
        @[Deprecated("Use `FilenameExtension` instead")]
        Mime = FilenameExtension
        @[Deprecated("Use `ContentTypeDeclaredByClient` instead")]
        ContentType = ContentTypeDeclaredByClient
      end

      macro included
        extend Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool::ClassMethods
      end

      # :nodoc:
      module ClassMethods
        # The analyzer this uploader uses. Override it to choose another.
        def tool_used_to_detect_mime_type : MimeTypeTool
          MimeTypeTool::FirstBytesOfFile
        end

        # Detects the MIME type of *file_contents* with this uploader's analyzer. Reads
        # the first `Gemma::NUMBER_OF_BYTES_READ_TO_DETECT_THE_FILE_TYPE` of *file_contents* and does not rewind it.
        def detect_mime_type_of(file_contents : IO) : String?
          metadata = FileMetadata.new(original_filename: Gemma.original_filename_given_by_client(file_contents))
          if declared = Gemma.content_type_declared_by_client(file_contents)
            metadata.custom_metadata["declared_content_type"] = declared
          end
          first_bytes_of_file = Gemma.read_first_bytes_of(file_contents, Gemma::NUMBER_OF_BYTES_READ_TO_DETECT_THE_FILE_TYPE)
          DetectMimeType.new(selected_mime_type_tool, first_bytes_of_file, metadata).perform
        end
      end

      def detect_mime_type_from(first_bytes_of_file : Bytes, metadata : FileMetadata) : String?
        DetectMimeType.new(self.class.selected_mime_type_tool, first_bytes_of_file, metadata).perform
      end

      # :nodoc:
      class DetectMimeType
        def initialize(@tool : MimeTypeTool, @first_bytes_of_file : Bytes, @metadata : FileMetadata)
        end

        # Returns the MIME type of the upload whose first bytes are *first_bytes_of_file*.
        def perform : String?
          first_bytes_of_file = @first_bytes_of_file
          metadata = @metadata
          case @tool
          when MimeTypeTool::FileCommand
            extract_with_file(first_bytes_of_file)
          when MimeTypeTool::FilenameExtension
            client_claim(first_bytes_of_file, metadata.original_filename.try { |name| MIME.from_filename?(name) })
          when MimeTypeTool::ContentTypeDeclaredByClient
            client_claim(first_bytes_of_file, metadata.custom_metadata["declared_content_type"]?)
          else
            FileTypeDetection::DetectMimeTypeFromFirstBytes.mime_type(first_bytes_of_file)
          end
        end

        # The sniffed type when the bytes are recognized; otherwise the
        # client's claim, unless it names active content.
        private def client_claim(first_bytes_of_file : Bytes, claim : String?) : String?
          if sniffed = FileTypeDetection::DetectMimeTypeFromFirstBytes.mime_type(first_bytes_of_file)
            return sniffed
          end
          return unless claim

          media_type_without_parameters = Gemma.media_type_without_parameters(claim)
          return unless media_type_without_parameters

          FileTypeDetection::LIST_OF_MIME_TYPES_A_BROWSER_WOULD_RUN.includes?(media_type_without_parameters) ? "application/octet-stream" : media_type_without_parameters
        end

        private def extract_with_file(first_bytes_of_file : Bytes) : String?
          # file(1) answers "application/x-empty" for no bytes.
          return if first_bytes_of_file.empty?

          stdout = IO::Memory.new
          stderr = IO::Memory.new
          status = begin
            Process.run("file", args: ["--mime-type", "--brief", "-"], output: stdout, error: stderr, input: IO::Memory.new(first_bytes_of_file, writable: false))
          rescue error : ::File::NotFoundError
            raise FileAnalysisCommandNotInstalledError.new("the file command-line tool is not installed", cause: error)
          end

          unless status.success?
            raise FileAnalysisFailedError.new("file command failed: #{stderr}")
          end

          stdout.to_s.strip.presence
        end
      end
    end
  end
end
