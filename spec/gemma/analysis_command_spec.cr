require "../spec_helper"

private class InspectFileContents < Gemma::Uploader
  include Gemma::UploaderFeatures::DetectMimeTypeWithChosenTool
  include Gemma::UploaderFeatures::RecordImageDimensions

  def self.tool_used_to_detect_mime_type : MimeTypeTool
    MimeTypeTool::FileCommand
  end

  def self.tool_used_to_read_dimensions : DimensionsTool
    DimensionsTool::IdentifyCommand
  end
end

private def with_analysis_command(command : String, script : String, & : -> Nil) : Nil
  folder = temporary_root
  old_path = ENV["PATH"]?
  begin
    Dir.mkdir_p(folder)
    path = File.join(folder, command)
    File.write(path, "#!/bin/sh\n#{script}\n")
    File.chmod(path, 0o700)
    ENV["PATH"] = folder
    yield
  ensure
    ENV["PATH"] = old_path
    FileUtils.rm_rf(folder)
  end
end

describe "analysis commands" do
  it "limits identify to a ping of the first raster frame" do
    script = <<-SCRIPT
      [ "$*" = "-ping -limit memory 256MiB -limit map 512MiB -limit disk 1GiB -limit time 10 -format %w %h
       -[0]" ] && echo "7 9"
      SCRIPT
    with_analysis_command("identify", script) do
      InspectFileContents.read_dimensions_in_pixels_of(IO::Memory.new(fixture_bytes("progressive.jpg"))).should eq({7, 9})
    end
  end

  it "keeps a missing identify visible during uploads" do
    with_analysis_command("file", "echo image/jpeg") do
      expect_raises(Gemma::FileAnalysisCommandNotInstalledError, "identify command is not installed") do
        InspectFileContents.upload_to_storage_named("temporary", IO::Memory.new(fixture_bytes("progressive.jpg")))
      end
    end
  end

  it "rejects SVG before invoking identify" do
    with_analysis_command("identify", "echo '7 9'") do
      expect_raises(Gemma::FileAnalysisFailedError, "cannot read image dimensions") do
        InspectFileContents.read_dimensions_in_pixels_of(fakeio("<svg/>"))
      end
    end
  end

  it "stops a stalled command even when it closes stdout" do
    with_analysis_command("file", "exec 1>&-; exec /bin/sleep 30") do
      started = Time.instant
      expect_raises(Gemma::FileAnalysisFailedError, "file exceeded 10 seconds") do
        InspectFileContents.detect_mime_type_of(fakeio("abc"))
      end
      elapsed = Time.instant - started
      elapsed.should be >= 10.seconds
      elapsed.should be < 11.seconds
    end
  end

  it "reports a failed tool and keeps diagnostic output out of the result" do
    with_analysis_command("file", "echo diagnostic >&2; exit 3") do
      expect_raises(Gemma::FileAnalysisFailedError, "file command failed") do
        InspectFileContents.detect_mime_type_of(fakeio("abc"))
      end
    end
  end

  it "accepts exactly 64 KiB" do
    with_analysis_command("file", "printf '%065536d' 0") do
      InspectFileContents.detect_mime_type_of(fakeio("abc")).try(&.bytesize).should eq(65_536)
    end
  end

  it "rejects output past 64 KiB" do
    with_analysis_command("file", "while :; do echo output; done") do
      expect_raises(Gemma::FileAnalysisFailedError, "file exceeded 65536 bytes of output") do
        InspectFileContents.detect_mime_type_of(fakeio("abc"))
      end
    end
  end
end

# Keep real pipes and OS status even when injecting a failure at wait.
private class FailedAnalysisWait < Process
  def wait : Process::Status
    super
    raise RuntimeError.new("wait failed")
  end
end

private class UnforeseenAnalysisFailure < Process
  getter failure = ArgumentError.new("nobody expected this")

  def wait : Process::Status
    super
    raise failure
  end
end

private class FailedAnalysisTermination < Process
  getter failure = RuntimeError.new("signal failed")

  def terminated? : Bool
    false
  end

  def terminate(*, graceful : Bool = true) : Nil
    raise failure
  end
end

private class AnalysisExitDuringTermination < Process
  @exited = false

  def terminated? : Bool
    @exited
  end

  def terminate(*, graceful : Bool = true) : Nil
    @exited = true
    raise RuntimeError.new("kill: No such process")
  end
end

# Deliver the collected status exactly when the timer checks the child.
private class AnalysisAtDeadline < Process
  @checked = Channel(Nil).new

  def wait : Process::Status
    status = super
    select
    when @checked.receive?
      status
    when timeout(11.seconds)
      raise "deadline check missing"
    end
  end

  def terminated? : Bool
    @checked.close
    super
  end
end

private class ObserveAnalysis < Gemma::RunFileAnalysisCommand
  def finish_analysis_at_deadline(child : Process) : String | Gemma::FileAnalysisFailedError
    finished = Channel(String | Gemma::FileAnalysisFailedError).new(1)
    finished.send("last bytes")
    finish_at_deadline(child, finished)
  end

  def collect(child : Process) : String
    run_with_deadline(child)
  end
end

private def collect_analysis(child : Process) : String
  started = Time.instant
  begin
    ObserveAnalysis.new("file", [] of String, "".to_slice).collect(child)
  ensure
    (Time.instant - started).should be < 11.seconds
    child.output.closed?.should be_true
    child.terminated?.should be_true
  end
end

describe Gemma::RunFileAnalysisCommand do
  it "rejects byte 65537 after the direct child exits" do
    child = Process.new("/bin/sh", ["-c", "(sleep 0.1; printf '%065537d' 0) &"], output: :pipe)
    expect_raises(Gemma::FileAnalysisFailedError, "file exceeded 65536 bytes of output") do
      collect_analysis(child)
    end
  end

  it "drains the pipe after the child exits" do
    child = Process.new("/bin/sh", ["-c", "(sleep 0.1; echo complete) &"], output: :pipe)
    collect_analysis(child).should eq("complete")
  end

  it "collects a child at exactly 65536 bytes" do
    child = Process.new("/bin/sh", ["-c", "printf '%065536d' 0"], output: :pipe)
    collect_analysis(child).should eq("0" * 65_536)
  end

  it "accepts a completed child at the deadline" do
    child = AnalysisAtDeadline.new("/bin/sh", ["-c", "echo complete"], output: :pipe)
    collect_analysis(child).should eq("complete")
  end

  it "closes stdout held by a grandchild at the deadline" do
    child = Process.new("/bin/sh", ["-c", "sleep 12 &"], output: :pipe)
    expect_raises(Gemma::FileAnalysisFailedError, "file exceeded 10 seconds") { collect_analysis(child) }
  end

  it "collects a running child when reading fails" do
    child = Process.new("/bin/sleep", ["30"], output: :pipe)
    child.output.close
    error = expect_raises(Gemma::FileAnalysisFailedError, "file command failed: Closed stream") { collect_analysis(child) }
    error.cause.should be_a(IO::Error)
  end

  it "reports a wait failure immediately" do
    child = FailedAnalysisWait.new("/bin/sh", ["-c", "exit 0"], output: :pipe)
    elapsed = Time.measure do
      error = expect_raises(Gemma::FileAnalysisFailedError, "file command failed: wait failed") { collect_analysis(child) }
      error.cause.should be_a(RuntimeError)
    end
    elapsed.should be < 1.second
  end

  it "reports an unforeseen failure immediately" do
    child = UnforeseenAnalysisFailure.new("/bin/sh", ["-c", "exit 0"], output: :pipe)
    elapsed = Time.measure do
      error = expect_raises(Gemma::FileAnalysisFailedError, "file command failed: nobody expected this") { collect_analysis(child) }
      error.cause.should be(child.failure)
    end
    elapsed.should be < 1.second
  end

  it "drains the final report when the child exits between the check and the signal" do
    child = AnalysisExitDuringTermination.new("/usr/bin/true", output: :pipe)
    begin
      ObserveAnalysis.new("file", [] of String, "".to_slice).finish_analysis_at_deadline(child).should eq("last bytes")
      child.terminated?.should be_true
    ensure
      child.wait
    end
  end

  it "closes output and preserves a failed signal while the child is still registered" do
    child = FailedAnalysisTermination.new("/usr/bin/true", output: :pipe)
    begin
      error = expect_raises(Gemma::FileAnalysisFailedError, "file command failed: signal failed") do
        ObserveAnalysis.new("file", [] of String, "".to_slice).finish_analysis_at_deadline(child)
      end
      error.cause.should be(child.failure)
      child.output.closed?.should be_true
    ensure
      child.wait
    end
  end

  it "reports a missing program as an analysis failure" do
    elapsed = Time.measure do
      error = expect_raises(Gemma::FileAnalysisFailedError, "missing-analyzer command is not installed") do
        Gemma::RunFileAnalysisCommand.new("missing-analyzer", [] of String, "".to_slice).perform
      end
      error.should be_a(Gemma::FileAnalysisCommandNotInstalledError)
    end
    elapsed.should be < 1.second
  end
end
