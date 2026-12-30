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

    # collar: none, analysis_command_spec injects wait errors and observes the private reader at the deadline.
    private def run_with_deadline(process : Process) : String
      # The reader owns wait. Its one report always fits, even after timeout.
      finished = Channel(String | FileAnalysisFailedError).new(1)
      spawn(name: "gemma-analysis") do
        # Return even unexpected exceptions to the caller across the fiber boundary.
        report = begin
          read_bounded_output(process)
        rescue error : FileAnalysisFailedError
          error
        end
        finished.send(report)
      end

      result = select
      when report = finished.receive
        report
      when timeout(DEADLINE)
        finish_at_deadline(process, finished)
      end
      raise result if result.is_a?(FileAnalysisFailedError)
      result
    end

    # collar: none, private timer branch exercised with a completed child and a held pipe in analysis_command_spec.
    private def finish_at_deadline(process : Process, finished : Channel(String | FileAnalysisFailedError)) : String | FileAnalysisFailedError
      begin
        unless terminate_if_running(process)
          # Let the reader drain an exited child's final bytes and report its status.
          select
          when report = finished.receive
            return report
          when timeout(250.milliseconds)
            # A descendant may still hold the write end.
          end
        end
      rescue error : RuntimeError
        raise FileAnalysisFailedError.new("#{@command} command failed: #{error.message}", cause: error)
      ensure
        process.output.close
      end
      select
      when finished.receive
        # The reader has collected the child.
      when timeout(500.milliseconds)
        # A late report still fits the buffered channel.
      end
      raise FileAnalysisFailedError.new("#{@command} exceeded 10 seconds")
    end

    # collar: none, analysis_command_spec injects both outcomes of the private check-to-signal race.
    private def terminate_if_running(process : Process) : Bool
      return false if process.terminated?
      process.terminate(graceful: false)
      true
    rescue error : RuntimeError
      # SIGCHLD can reap the process between the check and the signal.
      raise error unless process.terminated?
      false
    end

    # collar: none, analysis_command_spec exercises the private pipe through real commands at 65,536 and 65,537 bytes.
    private def read_bounded_output(process : Process) : String
      output = IO::Memory.new
      begin
        IO.copy(process.output, output, OUTPUT_LIMIT)
        if process.output.read_byte
          raise FileAnalysisFailedError.new("#{@command} exceeded #{OUTPUT_LIMIT} bytes of output")
        end
      rescue error
        terminate_if_running(process)
        raise error
      ensure
        status = process.wait
      end
      raise FileAnalysisFailedError.new("#{@command} command failed") unless status.success?
      output.to_s.strip
    rescue error : Exception
      # Keep analyzer failures intact and transport every other cause across the fiber.
      raise error if error.is_a?(FileAnalysisFailedError)
      raise FileAnalysisFailedError.new("#{@command} command failed: #{error.message}", cause: error)
    end
  end
end
