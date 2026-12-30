# frozen_string_literal: true

require "minitest/autorun"
require_relative "ci_spec_parts"

class CiSpecPartsTest < Minitest::Test
  def test_long_running_analysis_and_inherited_hooks_have_measured_times
    seconds = JSON.parse(File.read(CiSpecParts::TIMES))
    %w[analysis_command inherited_hooks].each do |group|
      assert_operator seconds.fetch("spec/gemma/#{group}_spec.cr", 0), :>, 0
    end
  end

  def test_every_spec_once_including_a_new_file
    files = Dir["spec/**/*_spec.cr"].sort
    assert_equal files, CiSpecParts.spec_files.sort
    seconds = JSON.parse(File.read(CiSpecParts::TIMES))
    [files, files + ["spec/unrecorded_spec.cr"]].each do |roster|
      (1..8).each do |count|
        parts = CiSpecParts.plan_parts(roster, count, seconds)
        assert_equal count, parts.size
        assert parts.none? { |part| part[:files].empty? }
        assert_equal roster.sort, parts.flat_map { |part| part[:files] }.sort, "coverage for #{count} parts"
      end
      assert_equal roster.sort, CiSpecParts.jobs(roster).values.flatten.sort
    end
  end

  def test_duplicate_examples_do_not_cover_an_omitted_file
    files = %w[spec/a_spec.cr spec/b_spec.cr]
    report = '<testcase file="/app/spec/a_spec.cr"/>' * 2
    error = assert_raises(RuntimeError) { CiSpecParts.verify_coverage(files, report) }
    assert_equal "No examples ran for spec/b_spec.cr", error.message
    CiSpecParts.verify_coverage(files, report + '<testcase file="spec/b_spec.cr"/>')
  end

  def test_median_and_lightest_part
    times = {"a" => 10, "b" => 4, "c" => 2, "d" => 1, "removed" => 80}
    parts = CiSpecParts.plan_parts(%w[a b c d new], 2, times)
    assert_equal [10, 10], parts.map { |part| part[:seconds] }
    assert_equal %w[b new c d], parts.last[:files]
    assert_equal 20, CiSpecParts.plan_parts(%w[a b c new], 1, times).first[:seconds]
    assert_equal 1, CiSpecParts.plan_parts(["new"], 1, {}).first[:seconds]
  end

  def test_part_bounds_and_missing_special_file
    [0, 9, 1.5].each do |count|
      error = assert_raises(ArgumentError) { CiSpecParts.plan_parts(CiSpecParts.spec_files, count, {}) }
      assert_equal "Expected 1 to 8 nonempty parts", error.message
    end
    error = assert_raises(RuntimeError) { CiSpecParts.jobs(CiSpecParts.spec_files - CiSpecParts::SPECIAL["legacy"]) }
    assert_equal "Each spec must run exactly once", error.message
  end
end
