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
      InspectFileContents.read_dimensions_in_pixels_of(fixture("progressive.jpg")).should eq({7, 9})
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
      elapsed.should be < 12.seconds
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
