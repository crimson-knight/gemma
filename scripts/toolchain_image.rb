# frozen_string_literal: true

# Publishes and fetches the finished CI toolchain image.
#
#   ruby scripts/toolchain_image.rb publish  # build ci/ and push it, once per content
#   ruby scripts/toolchain_image.rb use      # pull the pinned image and tag it gemma-ci
#
# The image carries the digest of the ci/ directory it was built from as a
# label, so a job can tell whether the pinned image still matches the files.

require "digest"
require "open3"

class ToolchainImage
  class Stop < StandardError; end

  NAME = "ghcr.io/crimson-knight/gemma-ci"
  LABEL = "consulting.agentc.gemma-ci.content"
  LOCAL_TAG = "gemma-ci"
  PIN_FILE = ".github/toolchain-image.lock"
  PIN = /\A#{Regexp.escape(NAME)}@sha256:\h{64}\z/

  # Runs a command and returns [succeeded, stdout]; stderr goes to the log.
  SHELL = lambda do |*command|
    output, status = Open3.capture2(*command)
    [status.success?, output]
  end

  # One digest over every file under `directory`: path, length and bytes.
  def self.content_digest(directory)
    digest = Digest::SHA256.new
    Dir.glob("**/*", File::FNM_DOTMATCH, base: directory).sort.each do |path|
      file = File.join(directory, path)
      next unless File.file?(file)

      bytes = File.binread(file)
      digest << path << "\0" << bytes.bytesize.to_s << "\0" << bytes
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

  def use
    reference = pinned_reference
    run!("docker", "pull", "--quiet", reference)
    built_from = label_of(reference)
    current = content_digest
    unless built_from == current
      raise Stop, "The pinned toolchain image was built from ci/ content #{built_from}, " \
                  "and ci/ is now #{current}. #{what_to_do}"
    end

    run!("docker", "tag", reference, LOCAL_TAG)
    @out.puts "Using #{reference}"
    reference
  end

  # Builds and pushes only when this ci/ content has no image yet, so a digest
  # that is already pinned keeps its tag.
  def publish
    current = content_digest
    tag = "#{NAME}:content-#{current}"
    found, = @shell.call("docker", "pull", "--quiet", tag)
    unless found
      context = File.join(@root, "ci")
      run!("docker", "build", "--label", "#{LABEL}=#{current}", "--tag", tag, context)
      run!("docker", "push", "--quiet", tag)
    end
    reference = run!("docker", "image", "inspect", "--format", "{{index .RepoDigests 0}}", tag).strip
    raise Stop, "Docker reported no usable digest for #{tag}: #{reference.inspect}" unless PIN.match?(reference)

    @out.puts "Pin this line in #{PIN_FILE}:\n#{reference}"
    reference
  end

  private

  def content_digest
    self.class.content_digest(File.join(@root, "ci"))
  end

  def label_of(reference)
    run!("docker", "image", "inspect", "--format", "{{index .Config.Labels \"#{LABEL}\"}}", reference).strip
  end

  def run!(*command)
    succeeded, output = @shell.call(*command)
    raise Stop, "Command failed: #{command.join(' ')}" unless succeeded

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
    ToolchainImage.new(File.expand_path("..", __dir__)).public_send(command)
  rescue ToolchainImage::Stop => e
    abort e.message
  end
end
