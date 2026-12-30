# frozen_string_literal: true

# Publishes and fetches the finished CI toolchain image.
#
#   ruby scripts/toolchain_image.rb publish  # build ci/ and push it, once per content
#   ruby scripts/toolchain_image.rb use      # export the verified digest in CI or tag it gemma-ci locally
#
# The image carries the digest of the ci/ directory it was built from as a
# label, so a job can tell whether the pinned image still matches the files.

require "digest"
require "find"
require "open3"

class ToolchainImage
  class Stop < StandardError; end

  NAME = "ghcr.io/crimson-knight/gemma-ci"
  LABEL = "consulting.agentc.gemma-ci.content"
  LOCAL_TAG = "gemma-ci"
  PIN_FILE = ".github/toolchain-image.lock"
  PIN = /\A#{Regexp.escape(NAME)}@sha256:\h{64}\z/

  # Keep successful inspect output separate from Docker's progress messages.
  SHELL = lambda do |*command|
    output, error, status = Open3.capture3(*command)
    if status.success?
      warn error unless error.empty?
      [true, output]
    else
      [false, error.empty? ? output : error]
    end
  end

  def self.content_digest(directory)
    directory = File.expand_path(directory)
    raise Stop, "Expected a directory at #{directory}." unless File.directory?(directory)

    digest = Digest::SHA256.new
    Find.find(directory, ignore_error: false) do |file|
      stat = File.lstat(file)
      unless stat.file? || stat.directory?
        raise Stop, "Expected a regular file or directory at #{file}."
      end
      next if file == directory

      path = file.delete_prefix("#{directory}/")
      bytes = stat.file? ? File.binread(file) : ""
      digest << path << "\0" << stat.ftype << "\0" << (stat.mode & 0o111).to_s << "\0"
      digest << bytes.bytesize.to_s << "\0" << bytes
    end
    digest.hexdigest
  end

  def initialize(root, shell: SHELL, out: $stdout)
    @root = root
    @shell = shell
    @out = out
  end

  # The one pinned reference in PIN_FILE; comment lines are allowed.
  def pinned_reference
    path = File.join(@root, PIN_FILE)
    raise Stop, "#{PIN_FILE} is missing. #{what_to_do}" unless File.file?(path)

    lines = File.readlines(path, chomp: true).reject { |line| line.empty? || line.start_with?("#") }
    return lines.first if lines.size == 1 && PIN.match?(lines.first)

    raise Stop, "#{PIN_FILE} must hold exactly one line of the form #{NAME}@sha256:<64 hex digits>."
  end

  def use(github_env: nil)
    reference = pinned_reference
    current = content_digest
    run!("docker", "pull", "--quiet", reference)
    built_from = label_of(reference)
    unless built_from == current
      raise Stop, "The pinned toolchain image was built from ci/ content #{built_from}, " \
                  "and ci/ is now #{current}. #{what_to_do}"
    end

    if github_env
      File.open(github_env, "a") { |file| file.puts "GEMMA_CI_IMAGE=#{reference}" }
    else
      run!("docker", "tag", reference, LOCAL_TAG)
    end
    @out.puts "Using #{reference}"
    reference
  end

  # Builds and pushes only when this ci/ content has no image yet, so a digest
  # that is already pinned keeps its tag.
  def publish
    current = content_digest
    tag = "#{NAME}:content-#{current}"
    unless pull_existing?(tag)
      context = File.join(@root, "ci")
      run!("docker", "build", "--label", "#{LABEL}=#{current}", "--tag", tag, context)
      run!("docker", "push", "--quiet", tag)
    end
    reference = run!("docker", "image", "inspect", "--format", "{{index .RepoDigests 0}}", tag).strip
    raise Stop, "Docker reported no usable digest for #{tag}: #{reference.inspect}" unless PIN.match?(reference)

    built_from = label_of(reference)
    unless built_from == current
      raise Stop, "Image #{reference} was built from ci/ content #{built_from}, expected #{current}."
    end

    @out.puts "Pin this line in #{PIN_FILE}:\n#{reference}"
    reference
  end

  private

  # Only a missing manifest permits a push. A missing credential helper,
  # for example, can also produce a "not found" diagnostic.
  def pull_existing?(tag)
    found, output = @shell.call("docker", "pull", "--quiet", tag)
    return true if found

    message = output.strip
    return false if message.match?(/(?:\A|: )manifest unknown(?:\z|: )/i)
    return false if message.match?(/(?:\A|: )(?:manifest for )?#{Regexp.escape(tag)}:? not found\z/i)
    return false if message.match?(/\A(?:Error response from daemon: )?not found\z/i)

    raise Stop, message.empty? ? "Command failed: docker pull --quiet #{tag}" : message
  end

  def content_digest
    self.class.content_digest(File.join(@root, "ci"))
  end

  def label_of(reference)
    run!("docker", "image", "inspect", "--format", "{{index .Config.Labels \"#{LABEL}\"}}", reference).strip
  end

  def run!(*command)
    succeeded, output = @shell.call(*command)
    unless succeeded
      raise Stop, output.strip unless output.strip.empty?

      raise Stop, "Command failed: #{command.join(' ')}"
    end

    output
  end

  def what_to_do
    "Let the image workflow finish for this ci/ content, copy the line it prints into " \
      "#{PIN_FILE}, and commit it."
  end
end

if $PROGRAM_NAME == __FILE__
  command = ARGV.first
  abort "usage: ruby scripts/toolchain_image.rb publish|use" unless %w[publish use].include?(command)

  begin
    image = ToolchainImage.new(File.expand_path("..", __dir__))
    command == "use" ? image.use(github_env: ENV["GITHUB_ENV"]) : image.publish
  rescue ToolchainImage::Stop => e
    abort e.message
  end
end
