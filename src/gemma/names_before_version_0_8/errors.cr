# Compatibility through the 0.x series. Remove in 1.0.0.
module Gemma
  @[Deprecated("Use `FileNotFoundInStorageError` instead")]
  alias FileNotFound = FileNotFoundInStorageError
  @[Deprecated("Use `FileExceedsMaximumSizeError` instead")]
  alias FileTooLarge = FileExceedsMaximumSizeError
  @[Deprecated("Use `InvalidFileContentsError` instead")]
  alias InvalidFile = InvalidFileContentsError
  @[Deprecated("Use `InvalidStorageLocationError` instead")]
  alias InvalidLocation = InvalidStorageLocationError
  @[Deprecated("Use `FileNotInTemporaryStorageError` instead")]
  alias NotCached = FileNotInTemporaryStorageError
  @[Deprecated("Use `NoFileAttachedError` instead")]
  alias NoFileAttached = NoFileAttachedError
  @[Deprecated("Use `StorageNotConfiguredError` instead")]
  alias StorageNotRegistered = StorageNotConfiguredError
  @[Deprecated("Use `FileAnalysisCommandNotInstalledError` instead")]
  alias AnalyzerMissing = FileAnalysisCommandNotInstalledError
  @[Deprecated("Use `FileAnalysisFailedError` instead")]
  alias AnalyzerFailed = FileAnalysisFailedError
end
