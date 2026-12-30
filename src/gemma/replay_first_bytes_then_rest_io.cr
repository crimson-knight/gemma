module Gemma
  # How many leading bytes of an upload the analyzers read. Large enough
  # for a JPEG's frame header after big EXIF and ICC segments.
  NUMBER_OF_BYTES_READ_TO_DETECT_THE_FILE_TYPE = 256 * 1024

  # Reads the bytes an upload's analyzers saw first, then the rest of the
  # source. Gemma reads a bounded first_bytes_of_file of every upload to detect its type
  # and dimensions, so it never needs to rewind the source: a socket or a
  # request body works as well as a file.
  # :nodoc:
  class ReplayFirstBytesThenRestIO < IO
    def initialize(@first_bytes_of_file : Bytes, @source : IO)
      @position_in_first_bytes = 0
    end

    def read(slice : Bytes) : Int32
      remaining_prefix = @first_bytes_of_file.size - @position_in_first_bytes
      if remaining_prefix > 0
        count = Math.min(remaining_prefix, slice.size)
        slice.copy_from(@first_bytes_of_file[@position_in_first_bytes, count].to_unsafe, count)
        @position_in_first_bytes += count
        return count
      end

      @source.read(slice)
    end

    def write(slice : Bytes) : NoReturn
      raise IO::Error.new("Gemma::ReplayFirstBytesThenRestIO is read-only")
    end
  end

  # Counts the bytes read through it and raises `Gemma::FileExceedsMaximumSizeError` as
  # soon as they exceed *limit* (when one is set), so an oversized upload is
  # refused while streaming instead of after it is stored.
  # :nodoc:
  class SizeLimitedIO < IO
    getter bytes_read : Int64 = 0_i64

    def initialize(@source : IO, @limit : Int64?)
    end

    def read(slice : Bytes) : Int32
      count = @source.read(slice)
      @bytes_read += count
      if (limit = @limit) && @bytes_read > limit
        raise FileExceedsMaximumSizeError.new("the file is larger than the #{limit}-byte limit")
      end
      count
    end

    def write(slice : Bytes) : NoReturn
      raise IO::Error.new("Gemma::SizeLimitedIO is read-only")
    end
  end

  # Reads up to *limit* bytes from *file_contents* (fewer only at end of file).
  # :nodoc:
  def self.read_first_bytes_of(file_contents : IO, limit : Int32) : Bytes
    buffer = Bytes.new(limit)
    filled = 0
    while filled < limit
      count = file_contents.read(buffer[filled, limit - filled])
      break if count == 0
      filled += count
    end
    buffer[0, filled]
  end
end
