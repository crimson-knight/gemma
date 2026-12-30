# frozen_string_literal: true

require "json"
require "open3"

module CiSpecParts
  # These files have their own jobs. The others share the timed parts.
  SPECIAL = {
    "legacy" => %w[spec/names_before_version_0_8/compatibility_spec.cr],
    "guides" => %w[spec/readme_examples_spec.cr spec/probes/json_any_probe_spec.cr],
    "minio" => %w[spec/gemma/storage/s3_minio_spec.cr],
    "servers" => %w[spec/integration/servers/commit_without_an_answer_spec.cr
                    spec/integration/servers/two_savers_and_lost_connections_spec.cr
                    spec/integration/servers/undone_save_spec.cr]
  }.freeze
  TIMES = File.join(__dir__, "ci_spec_times.json")
  PARTS = 2

  def self.spec_files
    output, status = Open3.capture2("git", "ls-files", "-z", "--", ":(glob)spec/**/*_spec.cr")
    raise "Cannot enumerate tracked specs" unless status.success? && !output.empty?

    output.split("\0")
  end

  def self.plan_parts(files, count, seconds)
    unless count.is_a?(Integer) && count.between?(1, 8) && count <= files.size
      raise ArgumentError, "Expected 1 to 8 nonempty parts"
    end

    known = seconds.values_at(*files).compact.sort
    median = known.empty? ? 1.0 : (known[(known.size - 1) / 2] + known[known.size / 2]) / 2.0
    weights = files.map { |file| [file, seconds.fetch(file, median)] }
    parts = Array.new(count) { {files: [], seconds: 0.0} }
    # Place the longest file left on the lightest part. Break ties by file count
    # so even a suite of zero-second examples fills every part.
    weights.sort_by { |file, duration| [-duration, file] }.each do |file, duration|
      part = parts.min_by { |entry| [entry[:seconds], entry[:files].length] }
      part[:files] << file
      part[:seconds] += duration
    end
    parts
  end

  # A successful compiler exit can still mean that an empty suite ran.
  # Every scheduled file must contribute an example to the JUnit report.
  def self.verify_coverage(files, report)
    recorded = report.scan(/<testcase\b[^>]*\bfile="([^"]+)"/).flatten
    missing = files.reject { |file| recorded.any? { |path| path == file || path.end_with?("/#{file}") } }
    raise "No examples ran for #{missing.join(', ')}" unless missing.empty?
  end

  def self.jobs(files = spec_files, seconds = JSON.parse(File.read(TIMES)))
    jobs = SPECIAL.dup
    parts = plan_parts(files - SPECIAL.values.flatten, PARTS, seconds)
    parts.each_with_index { |part, index| jobs["part-#{index + 1}"] = part[:files].sort }
    raise "Each spec must run exactly once" unless jobs.values.flatten.sort == files.sort

    jobs
  end
end

if $PROGRAM_NAME == __FILE__
  jobs = CiSpecParts.jobs
  if ARGV.empty?
    puts JSON.pretty_generate(jobs)
  else
    files = jobs.fetch(ARGV.fetch(0))
    if ARGV[1] == "verify"
      CiSpecParts.verify_coverage(files, File.read(".cc/junit/output.xml"))
    else
      exec(*ARGV.drop(1), *files)
    end
  end
end
