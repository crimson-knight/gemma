# frozen_string_literal: true

require "json"
require "open3"

module SelectCiChecks
  # Each value names the smallest run that includes the job.
  JOBS = {
    "select" => "docs", "documents" => "docs",
    "specs" => "all", "examples" => "all", "minio" => "all",
    "servers" => "all",
    "format" => "all", "lint" => "all", "naming" => "all",
    "floor" => "all", "mac" => "release"
  }.freeze
  SCOPES = %w[docs all release].freeze
  COMMIT = /\A[0-9a-f]{40}\z/

  def self.documentation_only?(paths)
    !paths.empty? && paths.all? { |path| path.match?(%r{\A(?:(?:docs|guides)/(?:[^/]+/)*)?[^/]+\.md\z}) }
  end

  def self.commit_available?(candidate)
    COMMIT.match?(candidate.to_s) && candidate != "0" * 40 &&
      system("git", "cat-file", "-e", "#{candidate}^{commit}", err: File::NULL)
  end

  def self.lint_base(candidate)
    return candidate if commit_available?(candidate)

    root, status = Open3.capture2("git", "rev-list", "--first-parent", "--max-parents=0", "HEAD")
    raise "Cannot determine the first commit" unless status.success? && COMMIT.match?(root.strip)

    root.strip
  end

  def self.choose_checks(event, ref, candidate, head)
    return "release" if event == "workflow_dispatch" ||
                        (event == "push" && ref.start_with?("refs/tags/", "refs/heads/release/"))
    return "all" unless %w[pull_request push].include?(event) && candidate == lint_base(candidate)

    # Include both sides of renames and both the PR head and its test merge.
    ranges = ["#{candidate}..HEAD"]
    if event == "pull_request"
      return "all" unless COMMIT.match?(head.to_s)

      ranges << "#{candidate}...#{head}"
    end
    ranges.each do |range|
      output, status = Open3.capture2("git", "diff", "--no-renames", "--name-only", "-z", range, "--", binmode: true)
      return "all" unless status.success? && documentation_only?(output.split("\0"))
    end
    "docs"
  end

  EXPECTED = SCOPES.to_h do |scope|
    enabled = SCOPES.take(SCOPES.index(scope) + 1)
    [scope, JOBS.transform_values { |minimum| enabled.include?(minimum) ? "success" : "skipped" }.freeze]
  end.freeze

  def self.required_checks_pass?(scope, results)
    SCOPES.include?(scope) && results == EXPECTED.fetch(scope)
  end
end

if $PROGRAM_NAME == __FILE__
  case ARGV.first
  when "select"
    scope = SelectCiChecks.choose_checks(ENV["GITHUB_EVENT_NAME"], ENV["GITHUB_REF"], ENV["BASE"], ENV["PR_HEAD"])
    puts "scope=#{scope}"
  when "base"
    puts SelectCiChecks.lint_base(ENV["BASE"])
  when "required"
    results = JSON.parse(ENV.fetch("NEEDS")).transform_values { |job| job.fetch("result") }
    scope = ENV.fetch("SCOPE")
    puts "Selection #{scope.inspect}, results #{results.inspect}"
    abort "Required checks did not match the selection" unless SelectCiChecks.required_checks_pass?(scope, results)
  else
    abort "usage: ruby scripts/ci_checks.rb select|base|required"
  end
end
