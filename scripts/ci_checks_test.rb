# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "ci_checks"

class CiChecksTest < Minitest::Test
  def test_mixed_paths_require_all_checks
    assert SelectCiChecks.documentation_only?(%w[README.md docs/api/guide.md GRANT_INTEGRATION.md])
    [%w[README.md src/gemma.cr], %w[docs/example.cr], %w[spec/helper.md], [], ["guide.md\n"]].each do |paths|
      refute SelectCiChecks.documentation_only?(paths), paths.inspect
    end
  end

  def test_missing_and_zero_base_use_first_parent_root
    list_of_commits = `git rev-list --first-parent HEAD`.lines.map(&:strip)
    [nil, "", "0" * 40, "f" * 40].each do |candidate|
      assert_equal list_of_commits.last, SelectCiChecks.lint_base(candidate)
    end
    assert_equal list_of_commits[1], SelectCiChecks.lint_base(list_of_commits[1])
  end

  def test_two_sides_of_a_rename_and_pr_merge
    Dir.mktmpdir do |root|
      Dir.chdir(root) do
        git("init", "-q")
        File.write("example.cr", "example")
        first = record_commit
        File.rename("example.cr", "example.md")
        second = record_commit
        assert_equal "all", SelectCiChecks.choose_checks("push", "refs/heads/master", first, nil)
        File.write("example.md", "edit")
        third = record_commit
        assert_equal "docs", SelectCiChecks.choose_checks("pull_request", "refs/pull/1/merge", second, third)
        assert_equal "docs", SelectCiChecks.choose_checks("push", "refs/heads/master", second, nil)
        File.write("app.cr", "app")
        record_commit
        assert_equal "all", SelectCiChecks.choose_checks("pull_request", "refs/pull/1/merge", second, third)
      end
    end
  end

  def test_mac_only_for_release_or_manual_run
    %w[refs/tags/v1 refs/heads/release/rc].each do |ref|
      assert_equal "release", SelectCiChecks.choose_checks("push", ref, nil, nil)
      assert_equal "all", SelectCiChecks.choose_checks("pull_request", ref, nil, nil)
    end
    assert_equal "release", SelectCiChecks.choose_checks("workflow_dispatch", "refs/heads/master", nil, nil)
    %w[push schedule repository_dispatch].each do |event|
      assert_equal "all", SelectCiChecks.choose_checks(event, "refs/heads/master", nil, nil)
    end
  end

  def test_a_skipped_chosen_job_fails_required_checks
    results = SelectCiChecks::EXPECTED.fetch("all")
    refute SelectCiChecks.required_checks_pass?("all", results.merge("specs" => "skipped"))
    refute SelectCiChecks.required_checks_pass?("all", results.merge("mac" => "success"))
    refute SelectCiChecks.required_checks_pass?("all", results.merge("extra" => "success"))
    refute SelectCiChecks.required_checks_pass?("all", results.reject { |job, _| job == "lint" })
    refute SelectCiChecks.required_checks_pass?("", results)
  end

  def test_all_result_combinations
    jobs = SelectCiChecks::JOBS.keys
    accepted = Hash.new { |hash, scope| hash[scope] = [] }
    %w[success skipped failure cancelled].repeated_permutation(jobs.size) do |values|
      results = jobs.zip(values).to_h
      SelectCiChecks::SCOPES.each do |scope|
        accepted[scope] << results if SelectCiChecks.required_checks_pass?(scope, results)
      end
    end
    {"docs" => %w[select documents], "all" => jobs - ["mac"], "release" => jobs}.each do |scope, chosen|
      assert_equal [jobs.to_h { |job| [job, chosen.include?(job) ? "success" : "skipped"] }], accepted[scope]
    end
  end

  private

  def record_commit
    git("add", ".")
    git("-c", "user.name=Fixture", "-c", "user.email=test@example.invalid", "commit", "-qm", "fixture")
    git("rev-parse", "HEAD").strip
  end

  def git(*args)
    output, status = Open3.capture2e("git", *args)
    assert status.success?, output
    output
  end
end
