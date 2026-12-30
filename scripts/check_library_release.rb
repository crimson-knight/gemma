# frozen_string_literal: true

require "open3"
require "yaml"

class CheckLibraryRelease
  REPOSITORIES = {"grant" => "crimson-knight/grant", "amber" => "amberframework/amber"}.freeze
  VERSION = /\A\d+\.\d+\.\d+(?:-[0-9A-Za-z]+(?:[.-][0-9A-Za-z]+)*)?\z/

  def initialize(library, version, commit)
    @library = library.downcase
    @repository = REPOSITORIES.fetch(@library) { raise ArgumentError, "Expected Grant or Amber" }
    @version = version.delete_prefix("v")
    raise ArgumentError, "Expected a release version" unless VERSION.match?(@version)
    raise ArgumentError, "Expected Amber V2" if @library == "amber" && !@version.start_with?("2.")
    raise ArgumentError, "Expected a full commit SHA" unless /\A[a-f0-9]{40}\z/.match?(commit)

    @commit = commit
  end

  def perform
    tag = "refs/tags/v#{@version}"
    output, status = Open3.capture2("git", "ls-remote", "--tags", "https://github.com/#{@repository}.git", tag, "#{tag}^{}")
    raise "Cannot read release tag" unless status.success?

    verify_release(output, tag)
    previous = YAML.safe_load(File.read("shard.lock")).fetch("shards")
    File.write("shard.yml", change_dependency(File.read("shard.yml")))
    # CI supplies the pinned Docker command. The local check uses the same Minecart release.
    yield @library
    system("git", "diff", "--", "shard.lock", exception: true)
    compare_lock(previous, YAML.safe_load(File.read("shard.lock")).fetch("shards"))
  end

  def verify_release(output, tag)
    refs = output.lines.map { |line| line.split.reverse }.to_h
    raise "Release tag does not match commit" unless (refs["#{tag}^{}"] || refs[tag]) == @commit
  end

  def change_dependency(manifest)
    entry = "  #{@library}:\n    github: #{@repository}\n    commit: #{@commit} # v#{@version}\n"
    pattern = /^  #{Regexp.escape(@library)}:\n(?:    [^\n]*\n)+/
    # Gemma uses Amber only in the downstream compatibility run.
    if @library == "amber" && !manifest.match?(pattern)
      manifest.sub(/^development_dependencies:\n/) { |header| header + entry }
    else
      raise "Missing #{@library} dependency" unless manifest.match?(pattern)

      manifest.sub(pattern, entry)
    end
  end

  def compare_lock(previous, current)
    # A flat lock cannot prove which parent required a shared dependency to move.
    # Keep the release experiment to one pin and identify every other change.
    list_of_other_pins = (previous.keys | current.keys) - [@library]
    list_of_changes = list_of_other_pins.reject do |key|
      previous.key?(key) && current.key?(key) && previous[key] == current[key]
    end
    unless list_of_changes.empty?
      raise "Only #{@library} may change. Review these pins separately: #{list_of_changes.sort.join(', ')}"
    end

    entry = current.fetch(@library)
    raise "Wrong release in lock" unless entry["version"] == "#{@version}+git.commit.#{@commit}" &&
                                         entry["git"] == "https://github.com/#{@repository}.git" &&
                                         /\Asha256-v2:[a-f0-9]{64}\z/.match?(entry["checksum"].to_s)
  end
end

if $PROGRAM_NAME == __FILE__
  release = CheckLibraryRelease.new(ENV.fetch("LIBRARY"), ENV.fetch("VERSION"), ENV.fetch("COMMIT"))
  release.perform do |library|
    system(*ARGV, "minecart", "lock", "--update", library, exception: true)
  end
end
