# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "stringio"
require_relative "toolchain_image"

class ToolchainImageTest < Minitest::Test
  NAME = ToolchainImage::NAME
  PINNED = "#{NAME}@sha256:#{'a' * 64}"

  def setup
    @root = Dir.mktmpdir("gemma-toolchain-image")
    write "ci/Dockerfile", "FROM base\n"
    write "ci/packages.lock", "file 1\n"
    @commands = []
    @out = StringIO.new
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_trailing_slashes_preserve_the_directory_digest
    assert_equal digest, ToolchainImage.content_digest(path("ci/"))
    assert_equal digest, ToolchainImage.content_digest(path("ci//"))
  end

  def test_file_in_place_of_context_stops
    file = path("ci/Dockerfile")
    error = assert_raises(ToolchainImage::Stop) { ToolchainImage.content_digest(file) }
    assert_equal "Expected a directory at #{file}.", error.message
  end

  def test_every_kind_of_change_to_ci_changes_the_content_digest
    changes = {
      add: -> { write "ci/extra", "" },
      remove: -> { File.delete(path("ci/packages.lock")) },
      replace: -> { write "ci/packages.lock", "file 2\n" },
      rename: -> { File.rename(path("ci/packages.lock"), path("ci/other.lock")) },
      move: -> { FileUtils.mkdir_p(path("ci/sub")) && File.rename(path("ci/packages.lock"), path("ci/sub/packages.lock")) },
      hidden: -> { write "ci/.dockerignore", "x\n" },
      directory: -> { Dir.mkdir(path("ci/empty")) },
    }
    changes.each do |kind, change|
      teardown
      setup
      before = digest
      change.call
      refute_equal before, digest, "#{kind} must change the digest"
    end
  end

  def test_digest_tracks_executable_bits_and_survives_a_copy
    file = path("ci/Dockerfile")
    File.chmod(0o644, file)
    before = digest
    File.chmod(0o755, file)
    refute_equal before, digest
    FileUtils.cp_r(path("ci"), path("copy"), preserve: true)
    assert_equal digest, ToolchainImage.content_digest(path("copy"))
  end

  def test_digest_rejects_a_link_to_identical_bytes
    file = path("ci/packages.lock")
    File.rename(file, path("outside"))
    File.symlink("../outside", file)
    pin PINNED
    error = assert_raises(ToolchainImage::Stop) { image(label: "unused").use }
    assert_equal "Expected a regular file or directory at #{file}.", error.message
    assert_empty @commands
  end

  def test_digest_rejects_a_special_file_before_reading_it
    pipe = path("ci/pipe")
    File.mkfifo(pipe)
    error = assert_raises(ToolchainImage::Stop) { digest }
    assert_equal "Expected a regular file or directory at #{pipe}.", error.message
  end

  def test_digest_keeps_file_boundaries
    write "ci/a", "bc"
    one = digest
    File.delete(path("ci/a"))
    write "ci/ab", "c"
    refute_equal one, digest
  end

  def test_use_tags_the_pinned_image_that_matches_ci
    pin PINNED
    assert_equal PINNED, image(label: digest).use
    assert_equal PINNED, @commands.fetch(1).last
    assert_equal ["docker", "tag", PINNED, "gemma-ci"], @commands.last
  end

  def test_ci_exports_only_the_verified_digest_to_later_steps
    pin PINNED
    env = path("github_env")
    File.write(env, "EXISTING=true\n")
    error = assert_raises(ToolchainImage::Stop) { image(label: "0" * 64).use(github_env: env) }
    assert_includes error.message, "and ci/ is now #{digest}."
    assert_equal "EXISTING=true\n", File.read(env)
    image(label: digest).use(github_env: env)
    assert_equal "EXISTING=true\nGEMMA_CI_IMAGE=#{PINNED}\n", File.read(env)
    refute @commands.any? { |command| command[1] == "tag" }
  end

  def test_use_stops_when_ci_moved_on_from_the_pinned_image
    pin PINNED
    error = assert_raises(ToolchainImage::Stop) { image(label: "0" * 64).use }
    assert_includes error.message, "and ci/ is now #{digest}. Let the image workflow finish"
    refute(@commands.any? { |command| command[1] == "tag" })
  end

  def test_use_stops_when_the_pull_fails
    pin PINNED
    error = assert_raises(ToolchainImage::Stop) { image(failing: "pull").use }
    assert_equal "Command failed: docker pull --quiet #{PINNED}", error.message
  end

  def test_use_stops_without_a_pin_file
    error = assert_raises(ToolchainImage::Stop) { image.use }
    assert_match(/\A\.github\/toolchain-image\.lock is missing\./, error.message)
    assert_empty @commands
  end

  def test_pin_accepts_only_one_full_digest_of_this_image
    ["#{NAME}:latest", "#{NAME}@sha256:#{'a' * 63}", "#{NAME}@sha256:#{'a' * 65}",
     "ghcr.io/other/gemma-ci@sha256:#{'a' * 64}", "#{PINNED}\n#{PINNED}", ""].each do |text|
      pin text
      error = assert_raises(ToolchainImage::Stop, text.inspect) { image.pinned_reference }
      assert_includes error.message, "must hold exactly one line"
    end
    pin "# why\n#{PINNED}\n"
    assert_equal PINNED, image.pinned_reference
  end

  def test_publish_builds_and_pushes_only_missing_content
    ["manifest for #{tag} not found: manifest unknown: manifest unknown",
     "failed to resolve reference \"#{tag}\": #{tag}: not found", "not found"].each do |message|
      @commands.clear
      assert_equal PINNED, image(pull_error: "Error response from daemon: #{message}").publish
      assert_equal %w[pull build push image image], @commands.map { |command| command[1] }
      assert_equal ["docker", "pull", "--quiet", tag], @commands.first
      assert_equal ["docker", "build", "--label", "#{ToolchainImage::LABEL}=#{digest}",
                    "--tag", tag, path("ci")], @commands[1]
      assert_equal ["docker", "push", "--quiet", tag], @commands[2]
      assert_equal [tag, PINNED], @commands.last(2).map(&:last)
    end
  end

  def test_publish_stops_on_registry_or_client_failure
    ["503 Service Unavailable", "unauthorized: denied", "credential helper not found",
     "Error response from daemon: proxy: not found"].each do |message|
      @commands.clear
      error = assert_raises(ToolchainImage::Stop) { image(pull_error: message).publish }
      assert_equal message, error.message
      assert_equal [["docker", "pull", "--quiet", tag]], @commands
      assert_empty @out.string
    end
  end

  def test_publish_rejects_a_wrong_label_without_printing_a_pin
    wrong = "0" * 64
    error = assert_raises(ToolchainImage::Stop) { image(label: wrong).publish }
    assert_equal "Image #{PINNED} was built from ci/ content #{wrong}, expected #{digest}.", error.message
    assert_equal %w[pull image image], @commands.map { |command| command[1] }
    assert_empty @out.string
  end

  def test_publish_keeps_the_image_that_already_exists
    assert_equal PINNED, image.publish
    assert_equal %w[pull image image], @commands.map { |command| command[1] }
    assert_equal [tag, tag, PINNED], @commands.map(&:last)
    assert_equal "Pin this line in #{ToolchainImage::PIN_FILE}:\n#{PINNED}\n", @out.string
  end

  def test_publish_stops_when_the_push_fails
    error = assert_raises(ToolchainImage::Stop) { image(pull_error: "manifest unknown", failing: "push").publish }
    assert_equal "Command failed: docker push --quiet #{tag}", error.message
    assert_empty @out.string
  end

  private

  def tag
    "#{NAME}:content-#{digest}"
  end

  def image(label: digest, failing: nil, pull_error: nil)
    shell = lambda do |*command|
      @commands << command
      next [false, pull_error] if command[1] == "pull" && pull_error
      next [false, ""] if failing == command[1]

      case command[4]
      when "{{index .RepoDigests 0}}"
        [true, command.last == tag ? "#{PINNED}\n" : ""]
      when "{{index .Config.Labels \"#{ToolchainImage::LABEL}\"}}"
        [true, command.last == PINNED ? "#{label}\n" : "other image\n"]
      else
        [true, ""]
      end
    end
    ToolchainImage.new(@root, shell: shell, out: @out)
  end

  def digest
    ToolchainImage.content_digest(path("ci"))
  end

  def pin(text)
    write ToolchainImage::PIN_FILE, "#{text}\n"
  end

  def path(name)
    File.join(@root, name)
  end

  def write(name, text)
    FileUtils.mkdir_p(File.dirname(path(name)))
    File.write(path(name), text)
  end
end
