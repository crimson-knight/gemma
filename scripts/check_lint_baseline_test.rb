# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "check_lint_baseline"

class CheckLintBaselineTest < Minitest::Test
  FINDING = {"path" => "src/file.cr", "line" => 3, "column" => 4, "classification" => "blocking",
             "rule" => "library/changed-method-collar", "message" => "Changed method #read has no public caller"}.freeze
  KEY = "src/file.cr\tlibrary/changed-method-collar\t#read"

  def report(*issues)
    blocking = issues.count { |issue| issue["classification"] == "blocking" }
    JSON.generate(issues: issues, blocking_count: blocking, advisory_count: issues.size - blocking)
  end

  def counts(*issues)
    CheckLintBaseline.count_findings(report(*issues), issues.empty? ? 0 : 1)
  end

  def with_list(count = 1)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "list")
      File.write(path, "#{KEY}\t#{count}\n")
      yield path
    end
  end

  def refusal(message, &block)
    error = assert_raises(CheckLintBaseline::Stop, &block)
    assert_equal message, error.message
  end

  def test_unreachable_push_still_checks_the_release_baseline
    listed = CheckLintBaseline.read_baseline(File.read(CheckLintBaseline::LIST))
    calls = []
    CheckLintBaseline.stub(:run_linter, ->(base) { calls << base; listed }) do
      capture_io { CheckLintBaseline.perform(false, "f" * 40) }
      assert_equal [CheckLintBaseline::RELEASE_BASE], calls
      refusal("Invalid lint base") { CheckLintBaseline.perform(false, "f" * 39) }
      refusal("Invalid lint base") { CheckLintBaseline.perform(false, "f" * 41) }
    end
    CheckLintBaseline.stub(:run_linter, counts(FINDING)) do
      refusal("New finding (+1): #{KEY}") { CheckLintBaseline.perform(false, "f" * 40) }
    end
  end

  def test_reachable_push_requires_both_checks
    base = `git rev-parse HEAD`.strip
    listed = CheckLintBaseline.read_baseline(File.read(CheckLintBaseline::LIST))
    calls = []
    CheckLintBaseline.stub(:run_linter, ->(revision) { calls << revision; revision == base ? {} : listed }) do
      capture_io { CheckLintBaseline.perform(false, base) }
      assert_equal [base, CheckLintBaseline::RELEASE_BASE], calls
    end
    CheckLintBaseline.stub(:run_linter, counts(FINDING)) do
      refusal("Changed code needs proof:\n#{KEY}") { CheckLintBaseline.perform(false, base) }
    end
  end

  def test_equal_after_moving_lines
    with_list do |path|
      CheckLintBaseline.check_baseline(path, counts(FINDING.merge("line" => 77, "column" => 1)), false)
      assert_equal "#{KEY}\t1\n", File.read(path)
    end
  end

  def test_new_method_and_renamed_file_each_stop_even_when_the_total_falls
    with_list(2) do |path|
      [FINDING.merge("path" => "src/other.cr"), FINDING.merge("message" => "Method #write has no matching describe")].each do |issue|
        actual = counts(issue)
        [true, false].each do |write|
          refusal("New finding (+1): #{actual.keys.first}") { CheckLintBaseline.check_baseline(path, actual, write) }
          assert_equal "#{KEY}\t2\n", File.read(path)
        end
      end
    end
  end

  def test_same_method_twice_and_shrink_to_zero
    with_list do |path|
      twice = counts(FINDING, FINDING.merge("line" => 11))
      refusal("New finding (+1): #{KEY}") { CheckLintBaseline.check_baseline(path, twice, true) }
      assert_equal "#{KEY}\t1\n", File.read(path)
      File.write(path, "#{KEY}\t2\n")
      CheckLintBaseline.check_baseline(path, twice, false)
      [counts(FINDING), counts].each do |actual|
        refusal("Gone finding (-1): #{KEY}\nRun ruby scripts/check_lint_baseline.rb --write") do
          CheckLintBaseline.check_baseline(path, actual, false)
        end
        CheckLintBaseline.check_baseline(path, actual, true)
        CheckLintBaseline.check_baseline(path, actual, false)
      end
      assert_empty File.read(path)
    end
  end

  def test_advisories_and_distinct_messages_count
    first = FINDING.merge("classification" => "advisory", "rule" => "example", "message" => "first")
    actual = CheckLintBaseline.count_findings(report(first, first.merge("message" => "second")), 0)
    assert_equal({"src/file.cr\texample\tfirst" => 1, "src/file.cr\texample\tsecond" => 1}, actual)
  end

  def test_crash_empty_and_partial_reports_stop
    [nil, 2, 139].each do |status|
      refusal("amber-lsp crashed (exit #{status.inspect})") do
        CheckLintBaseline.count_findings(report(FINDING), status)
      end
    end
    refusal("amber-lsp failed (exit 0, expected 1)") { CheckLintBaseline.count_findings(report(FINDING), 0) }
    refusal("amber-lsp failed (exit 1, expected 0)") { CheckLintBaseline.count_findings(report, 1) }
    ["", "  \n", "fatal", "{}", "[]", report(FINDING).sub('"blocking_count":1', '"blocking_count":0'),
     report(FINDING.merge("path" => ""))].each do |output|
      refusal("Empty or invalid amber-lsp report") { CheckLintBaseline.count_findings(output, 1) }
    end
  end

  def test_baseline_cannot_grow_by_editing_it
    with_list(2) do |path|
      refusal("New finding (+1): #{KEY}") do
        CheckLintBaseline.check_baseline(path, counts(FINDING, FINDING), false, "#{KEY}\t1\n")
      end
    end
  end

  def test_rejects_duplicate_rows_zero_and_unsorted_counts
    row = "#{KEY}\t1\n"
    [row * 2, "#{KEY}\t0\n", row + row.sub("file", "a"), "#{KEY}\tx\n"].each do |bad|
      refusal("Invalid lint baseline") { CheckLintBaseline.read_baseline(bad) }
    end
  end
end
