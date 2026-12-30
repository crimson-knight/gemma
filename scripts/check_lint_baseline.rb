# frozen_string_literal: true

require "json"
require "open3"
require_relative "ci_checks"

module CheckLintBaseline
  class Stop < StandardError; end

  # Keep the release comparison fixed so an unrelated PR still sees the whole list.
  RELEASE_BASE = "a1dde3541672e8c0d0874696aad879ce7fa99a89"
  LIST = "scripts/lint_baseline.txt"
  INVALID = "Empty or invalid amber-lsp report"

  def self.count_findings(output, status)
    raise Stop, "amber-lsp crashed (exit #{status.inspect})" unless [0, 1].include?(status)

    report = JSON.parse(output)
    issues = report.fetch("issues")
    raise Stop, INVALID unless issues.is_a?(Array)

    counts = Hash.new(0)
    blocking = 0
    issues.each do |issue|
      path, rule, message, classification = issue.values_at("path", "rule", "message", "classification")
      raise Stop, INVALID unless [path, rule, message].all? { |field| field.is_a?(String) && field.match?(/\A[^\t\r\n]+\z/) }
      raise Stop, INVALID unless %w[blocking advisory].include?(classification)

      blocking += 1 if classification == "blocking"
      method = case rule
               when "library/changed-method-collar" then message[/\A(?:Changed method|Method) (\S+)/, 1]
               when "library/public-method-has-spec" then message[/describe "#([^"]+)"/, 1]
               end
      counts[[path, rule, method || message].join("\t")] += 1
    end
    raise Stop, INVALID unless report["blocking_count"] == blocking && report["advisory_count"] == issues.size - blocking

    expected = blocking.zero? ? 0 : 1
    raise Stop, "amber-lsp failed (exit #{status.inspect}, expected #{expected})" unless status == expected

    counts
  rescue JSON::ParserError, KeyError, TypeError, NoMethodError
    raise Stop, INVALID
  end

  def self.read_baseline(text)
    counts = {}
    previous = ""
    text.each_line(chomp: true) do |line|
      match = /\A([^\t]+\t[^\t]+\t[^\t]+)\t([1-9]\d*)\z/.match(line)
      raise Stop, "Invalid lint baseline" unless match && match[1] > previous

      previous = match[1]
      counts[previous] = match[2].to_i
    end
    counts
  end

  # Equality passes. Only an explicit refresh may remove occurrences.
  def self.compare_findings(current, allowed)
    current.sort.map do |key, count|
      extra = count - allowed.fetch(key, 0)
      yield key, extra if extra.positive?
    end.compact
  end

  def self.check_baseline(path, actual, write, prior = nil)
    listed = read_baseline(File.read(path))
    [listed, prior && read_baseline(prior)].compact.each do |allowed|
      added = compare_findings(actual, allowed) { |key, count| "New finding (+#{count}): #{key}" }
      raise Stop, added.join("\n") unless added.empty?
    end
    gone = compare_findings(listed, actual) { |key, count| "Gone finding (-#{count}): #{key}" }
    return if gone.empty?
    raise Stop, (gone + ["Run ruby scripts/check_lint_baseline.rb --write"]).join("\n") unless write

    File.write(path, actual.sort.map { |key, count| "#{key}\t#{count}\n" }.join)
  end

  def self.run_linter(base)
    image = ENV["GEMMA_CI_IMAGE"] || ENV["GEMMA_LINT_IMAGE"]
    command = image ? ["docker", "run", "--rm", "-v", "#{Dir.pwd}:/app", image] : []
    output, status = Open3.capture2(*command, "amber-lsp", "check", "--since", base,
                                   "--root", image ? "/app" : Dir.pwd, "--format", "json")
    count_findings(output, status.exitstatus)
  end

  def self.perform(write, base)
    prior = nil
    raise Stop, "Invalid lint base" unless base.to_s.empty? || SelectCiChecks::COMMIT.match?(base)

    # After a force push only the fixed release comparison may be available.
    if base != RELEASE_BASE && SelectCiChecks.commit_available?(base)
      prior, status = Open3.capture2("git", "show", "#{base}:#{LIST}")
      raise Stop, "Cannot read the lint baseline at #{base}" unless status.success?

      # A method touched again must now carry its proof, even when listed.
      changed = run_linter(base)
      raise Stop, "Changed code needs proof:\n#{changed.keys.sort.join("\n")}" unless changed.empty?
    end
    actual = run_linter(RELEASE_BASE)
    check_baseline(LIST, actual, write, prior)
    puts "Lint baseline matches #{actual.values.sum} findings"
  end
end

if $PROGRAM_NAME == __FILE__
  abort "usage: ruby scripts/check_lint_baseline.rb [--write]" unless [[], ["--write"]].include?(ARGV)
  begin
    CheckLintBaseline.perform(ARGV == ["--write"], ENV["BASE"])
  rescue CheckLintBaseline::Stop, SystemCallError => error
    abort error.message
  end
end
