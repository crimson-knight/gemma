# frozen_string_literal: true

require "minitest/autorun"
require "yaml"
require_relative "ci_checks"
require_relative "ci_spec_parts"
require_relative "compile_guide_example"

class CiWorkflowTest < Minitest::Test
  WORKFLOWS = Dir[".github/workflows/*.yml"].to_h do |path|
    [File.basename(path), YAML.safe_load(File.read(path), aliases: true)]
  end
  CI = WORKFLOWS.fetch("ci.yml")
  JOBS = CI.fetch("jobs")

  def test_decision_covers_every_job_and_parallel_part
    required = JOBS.fetch("required")
    assert_equal "Required checks", required["name"]
    assert_equal "always()", required["if"]
    assert_equal SelectCiChecks::JOBS.keys.sort, required.fetch("needs").sort
    assert_equal required["needs"].sort, (JOBS.keys - %w[required report]).sort
    SelectCiChecks::JOBS.each do |job, group|
      next if job == "select"

      assert_equal "select", JOBS[job]["needs"]
      expected = {"docs" => nil, "all" => "needs.select.outputs.scope != 'docs'",
                  "release" => "needs.select.outputs.scope == 'release'"}.fetch(group)
      assert_equal expected.to_s, JOBS[job]["if"].to_s
    end
    %w[documents specs examples].each { |job| assert_equal false, JOBS.dig(job, "strategy", "fail-fast") }
    groups = JOBS.dig("specs", "strategy", "matrix", "group") +
             JOBS.dig("documents", "strategy", "matrix", "check") - %w[docs probes]
    assert_equal CiSpecParts.jobs.keys.sort, (groups + %w[minio servers]).sort
    assert_equal Dir["examples/*.cr"].sort, JOBS.dig("examples", "strategy", "matrix", "example").map { |file| "examples/#{file}.cr" }.sort
  end

  def test_history_concurrency_and_release_triggers
    %w[select lint].each { |job| assert_equal 0, JOBS[job]["steps"].first.dig("with", "fetch-depth") }
    assert_equal "${{ github.event_name == 'pull_request' }}", CI.dig("concurrency", "cancel-in-progress")
    assert_includes CI.dig("concurrency", "group"), "github.event.pull_request.number) || github.run_id"
    events = WORKFLOWS.fetch("library-release.yml").fetch(true)
    assert_equal %w[commit library version], events.dig("workflow_dispatch", "inputs").keys.sort
    assert_equal ["library-release"], events.dig("repository_dispatch", "types")
    assert_equal "macos-15", JOBS["mac"]["runs-on"]
    assert_equal ["mac"], JOBS.select { |_, job| job["steps"].to_s.include?("~imagemagick") }.keys
    floor = YAML.safe_load(File.read("shard.yml")).fetch("crystal").split.fetch(1).delete_suffix(",")
    assert_match(/\Acrystallang\/crystal:#{Regexp.escape(floor)}@sha256:\h{64}\z/, JOBS["floor"]["steps"].last.dig("env", "FLOOR"))
    assert_includes JOBS["floor"]["steps"].last.fetch("run"), 'CRYSTAL_WORKERS=1 crystal build --threads 1 "$source"'
  end

  def test_first_pull_request_uses_the_baseline_and_distinct_timing_artifacts
    assert CI.fetch(true).key?("pull_request")
    assert_equal 1, JOBS.values.count { |job| job["name"] == "Required checks" }
    JOBS.each do |job, definition|
      checkout = definition.fetch("steps").first.fetch("with")
      assert_equal false, checkout["persist-credentials"], job
      depth = %w[select lint].include?(job) ? 0 : 1
      assert_equal depth, checkout.fetch("fetch-depth", 1), job
    end
    lint = JOBS.fetch("lint")
    assert_equal "ruby scripts/check_lint_baseline.rb", lint.fetch("steps").last.fetch("run")
    assert_equal "ruby scripts/toolchain_image.rb use", lint.fetch("steps")[1].fetch("run")
    %w[documents specs].each do |job|
      timings = JOBS[job].fetch("steps").last.fetch("with")
      assert_equal 'timings-${{ strategy.job-index }}-${{ github.job }}', timings["name"]
      assert_equal ".cc/junit/output.xml", timings["path"]
      assert_equal true, timings["include-hidden-files"]
    end
  end

  def test_toolchain_runs_use_the_verified_digest
    %w[ci.yml library-release.yml].each do |workflow|
      WORKFLOWS.fetch(workflow).fetch("jobs").each_value do |job|
        commands = job.fetch("steps").map { |step| step["run"] }.compact
        commands.grep(/docker run --rm/).each do |command|
          next if command.include?('"$FLOOR"')

          assert_includes commands.take(commands.index(command)), "ruby scripts/toolchain_image.rb use"
          assert_includes command, '"$GEMMA_CI_IMAGE"'
        end
      end
    end
  end

  def test_permissions_pins_and_budgets
    WORKFLOWS.each do |path, workflow|
      assert_equal({"contents" => "read"}, workflow["permissions"], path)
      workflow["jobs"].each do |job, details|
        permissions = details.fetch("permissions", workflow["permissions"])
        assert_equal "read", permissions["contents"]
        assert_equal job == "report", permissions["issues"] == "write"
        budget = details.fetch("timeout-minutes")
        if job == "compatibility"
          assert_equal "${{ matrix.target == 'suite' && 6 || 3 }}", budget
        else
          assert_equal job == "mac" ? 6 : 3, budget
        end
        details.fetch("steps").each do |step|
          assert_match(/@[a-f0-9]{40}\z/, step["uses"]) if step["uses"]
          if step["uses"].to_s.start_with?("actions/checkout@")
            assert_equal false, step.dig("with", "persist-credentials"), "#{path} #{job}"
          end
        end
      end
    end
  end

  def test_guide_fragments_keep_their_own_context
    programs = CompileGuideExample.programs
    assert_includes programs["grant"], "saved.list_of_documents"
    assert_includes programs["before"], "has_one_attached :photo"
    assert_includes programs["after"], "has_one_attached_file :photo"
    error = assert_raises(RuntimeError) { CompileGuideExample.blocks("GRANT_INTEGRATION.md", 6) }
    assert_equal "GRANT_INTEGRATION.md: expected 6 Crystal examples, found 7", error.message
  end
end
