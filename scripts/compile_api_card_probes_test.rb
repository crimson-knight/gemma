# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "tmpdir"

class CompileApiCardProbesTest < Minitest::Test
  SCRIPT = "scripts/compile_api_card_probes.sh"
  NESTED = "spec/api_card_probes/a folder/deeper/broken file.cr"
  TOP = "spec/api_card_probes/top.cr"

  def setup
    @root = Dir.mktmpdir("gemma-probes")
    FileUtils.mkdir_p(File.join(@root, File.dirname(NESTED)))
    FileUtils.mkdir_p(File.join(@root, "scripts"))
    FileUtils.cp(File.join(__dir__, File.basename(SCRIPT)), File.join(@root, SCRIPT))
    stub_command("minecart", "exit 0")
    stub_command("crystal-alpha", <<~'SH')
      echo "$4" >> compiled
      if [ "$4" = "$FAILED_PROBE" ]; then
        echo 'Error: planted failure' >&2
        exit 1
      fi
    SH
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_nested_failure_is_named_and_other_probes_still_run
    add_probes
    output, status = run_probes(NESTED)
    assert_equal 1, status.exitstatus
    assert_includes output, "Compile error in #{NESTED}:\nError: planted failure\n"
    assert_includes output, "RED (errors=1, warnings=0, probes=2)"
  end

  def test_both_probes_run_in_stable_order
    add_probes
    output, status = run_probes
    assert_equal 0, status.exitstatus, output
    assert_equal "Probe compile result: GREEN (errors=0, warnings=0, probes=2)\n", output
    assert_equal [NESTED, TOP], File.readlines(File.join(@root, "compiled"), chomp: true)
  end

  def test_empty_directory_is_refused
    output, status = run_probes
    assert_equal 1, status.exitstatus
    assert_equal "Probe compile result: RED (0 probe files found)\n", output
  end

  def test_failed_discovery_cannot_pass_with_a_partial_list
    add_probes
    stub_command("find", "echo #{TOP}\necho 'find: unreadable directory' >&2\nexit 1")
    output, status = run_probes
    assert_equal 1, status.exitstatus
    assert_equal "find: unreadable directory\n", output
    refute File.exist?(File.join(@root, "compiled"))
  end

  private

  def add_probes
    [TOP, NESTED].each { |file| FileUtils.touch(File.join(@root, file)) }
  end

  def stub_command(name, body)
    path = File.join(@root, name)
    File.write(path, "#!/bin/sh\n#{body}\n")
    File.chmod(0o755, path)
  end

  def run_probes(failure = "")
    env = {"PATH" => "#{@root}:#{ENV.fetch('PATH')}", "FAILED_PROBE" => failure}
    Open3.capture2e(env, "sh", SCRIPT, chdir: @root)
  end
end
