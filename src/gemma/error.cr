module Gemma
  # Base class for every error Gemma raises.
  class Error < Exception
  end

  # Raised when a file is not a valid IO.
  class InvalidFileContentsError < Error
    def initialize(io : T, list_of_missing_methods : U) forall T, U
      super "#{io.inspect} is not a valid IO object (it doesn't respond to #{list_of_missing_methods.map { |method_name, _| "##{method_name}" }.join(", ")})"
    end
  end

  # Raised by a storage when the file it is asked for does not exist.
  class FileNotFoundInStorageError < Error
  end

  # Raised by the attacher when an assigned uploaded file is not cached.
  class FileNotInTemporaryStorageError < Error
  end

  # Raised when a location (a file id) is malformed or would resolve outside
  # its storage, such as `../../etc/hosts`.
  class InvalidStorageLocationError < Error
  end

  # Raised when a storage key has no storage registered in `Gemma.settings`.
  class StorageNotConfiguredError < Error
  end

  # Raised by `Gemma::FileAttachment#attached_file!` when no file is attached.
  class NoFileAttachedError < Error
  end

  # Raised when an analyzer's external command (`file`, ImageMagick's
  # `identify`) is not installed.
  class FileAnalysisCommandNotInstalledError < Error
  end

  # Raised when an analyzer ran but could not read the file.
  class FileAnalysisFailedError < Error
  end

  # Raised while an upload streams, as soon as it passes the uploader's
  # `maximum_file_size_in_bytes`. Nothing is left in storage.
  class FileExceedsMaximumSizeError < Error
  end
end
