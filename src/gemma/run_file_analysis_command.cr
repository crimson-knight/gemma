module Gemma
  # Runs an analyzer with a bounded input sample, deadline and output.
  # :nodoc:
  class RunFileAnalysisCommand
    DEADLINE     = 10.seconds
    OUTPUT_LIMIT = 65_536_u32

    def initialize(@command : String, @list_of_arguments : Array(String), @sample : Bytes)
    end

    def perform : String
      # A seekable input avoids blocking a writer when the tool reads only
      # part of the sample. Only stdout is captured, stderr goes to the null device.
      Gemma.with_temporary_copy_of(IO::Memory.new(@sample, writable: false)) do |input|
        process = Process.new(@command, @list_of_arguments, input: input, output: :pipe, error: :close)
        run_with_deadline(process)
      end
    rescue error : File::NotFoundError
      raise FileAnalysisCommandNotInstalledError.new("#{@command} command is not installed", cause: error)
    rescue error : IO::Error
      raise FileAnalysisFailedError.new("#{@command} command failed: #{error.message}", cause: error)
    end

    private def run_with_deadline(process : Process) : String
      finished = Channel(String | Exception).new(1)
      spawn do
        finished.send(read_bounded_output(process))
      rescue error : FileAnalysisFailedError | IO::Error
        finished.send(error)
      end

      select
      when result = finished.receive
        raise result if result.is_a?(Exception)
        result
      when timeout(DEADLINE)
        # The reader owns wait, including when stdout closes before exit.
        process.terminate(graceful: false)
        # A descendant may still hold the write end of the pipe.
        process.output.close
        finished.receive
        raise FileAnalysisFailedError.new("#{@command} exceeded 10 seconds")
      end
    end

    private def read_bounded_output(process : Process) : String
      begin
        output = IO::Memory.new
        IO.copy(process.output, output, OUTPUT_LIMIT)
        if process.output.read_byte
          raise FileAnalysisFailedError.new("#{@command} exceeded #{OUTPUT_LIMIT} bytes of output")
        end
      rescue error
        process.terminate(graceful: false) unless process.output.closed?
        raise error
      ensure
        status = process.wait
      end
      raise FileAnalysisFailedError.new("#{@command} command failed") unless status.success?
      output.to_s.strip
    end
  end
end
