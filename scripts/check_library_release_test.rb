# frozen_string_literal: true

require "minitest/autorun"
require_relative "check_library_release"
require_relative "report_failed_checks"

class CheckLibraryReleaseTest < Minitest::Test
  SHA = "a" * 40
  URL = "https://github.com/example/gemma/actions/runs/123"

  def test_invalid_inputs_and_mismatched_annotated_tag
    [["other", "1.0.0", SHA, "Expected Grant or Amber"],
     ["Amber", "1.5.0", SHA, "Expected Amber V2"],
     ["grant", "v0.3;exit", SHA, "Expected a release version"],
     ["grant", "0.3.0", SHA.chop, "Expected a full commit SHA"],
     ["grant", "0.3.0", SHA + "0", "Expected a full commit SHA"]].each do |library, version, commit, message|
      error = assert_raises(ArgumentError) { CheckLibraryRelease.new(library, version, commit) }
      assert_equal message, error.message
    end
    release = CheckLibraryRelease.new("grant", "v0.32.6", SHA)
    tag = "refs/tags/v0.32.6"
    release.verify_release("#{SHA}\t#{tag}", tag)
    release.verify_release("other\t#{tag}\n#{SHA}\t#{tag}^{}", tag)
    error = assert_raises(RuntimeError) { release.verify_release("#{SHA}\t#{tag}\nother\t#{tag}^{}", tag) }
    assert_equal "Release tag does not match commit", error.message
  end

  def test_only_one_pin_moves_and_amber_can_join_the_test_app
    manifest = File.read("shard.yml")
    previous = YAML.safe_load(manifest).fetch("development_dependencies")
    lock = YAML.safe_load(File.read("shard.lock")).fetch("shards")
    {"grant" => "0.32.7", "amber" => "2.0.0-rc.1"}.each do |library, version|
      release = CheckLibraryRelease.new(library, version, SHA)
      changed = YAML.safe_load(release.change_dependency(manifest)).fetch("development_dependencies")
      repo = CheckLibraryRelease::REPOSITORIES.fetch(library)
      assert_equal previous.merge(library => {"github" => repo, "commit" => SHA}), changed
      entry = {"version" => "#{version}+git.commit.#{SHA}", "git" => "https://github.com/#{repo}.git",
               "checksum" => "sha256-v2:#{'f' * 64}"}
      candidate = lock.merge(library => entry)
      release.compare_lock(lock, candidate)
      error = assert_raises(RuntimeError) { release.compare_lock(lock, candidate.merge("webmock" => {})) }
      assert_equal "Only #{library} may change. Review these pins separately: webmock", error.message
      # The flat lock cannot tell which parent required a shared dependency to move.
      bumped = lock.fetch("mica").merge("version" => "0.10.7", "checksum" => "sha256-v2:#{'e' * 64}")
      error = assert_raises(RuntimeError) { release.compare_lock(lock, candidate.merge("mica" => bumped)) }
      assert_equal "Only #{library} may change. Review these pins separately: mica", error.message
      extra = candidate.merge("extra" => bumped).reject { |key, _| key == "beryl" }
      error = assert_raises(RuntimeError) { release.compare_lock(lock, extra) }
      assert_equal "Only #{library} may change. Review these pins separately: beryl, extra", error.message
      error = assert_raises(RuntimeError) { release.compare_lock(lock, candidate.merge("extra" => nil)) }
      assert_equal "Only #{library} may change. Review these pins separately: extra", error.message
      entry["checksum"] = nil
      error = assert_raises(RuntimeError) { release.compare_lock(lock, candidate) }
      assert_equal "Wrong release in lock", error.message
    end
  end

  def test_disabled_issues_stop_in_one_sentence
    error = assert_raises(RuntimeError) do
      ReportFailedChecks.report_issue("repo", URL) do |*args|
        assert_equal ["repo", "--jq", ".has_issues"], args
        "false"
      end
    end
    assert_equal "Issues are disabled for this repository, so Gemma could not report #{URL}.", error.message
  end

  def test_create_once_then_update_on_a_later_page
    title = ReportFailedChecks::TITLE
    pages = [[{"title" => title, "pull_request" => {}}]]
    [["POST", "repo/issues"], ["PATCH", "repo/issues/42"]].each do |method, destination|
      calls = []
      ReportFailedChecks.report_issue("repo", URL) do |*args|
        calls << args
        calls.size == 1 ? "true" : JSON.generate(pages)
      end
      assert_equal 3, calls.size
      assert_equal [destination, "--method", method, "-f", "title=#{title}", "-f", "body=Latest failing run: #{URL}"], calls.last
      pages << [{"title" => title, "number" => 42}]
    end
  end
end
