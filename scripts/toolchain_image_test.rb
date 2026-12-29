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
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_every_kind_of_change_to_ci_changes_the_content_digest
    changes = {
      add: -> { write "ci/extra", "" },
      remove: -> { File.delete(path("ci/packages.lock")) },
      replace: -> { write "ci/packages.lock", "file 2\n" },
      rename: -> { File.rename(path("ci/packages.lock"), path("ci/other.lock")) },
      move: -> { FileUtils.mkdir_p(path("ci/sub")) && File.rename(path("ci/packages.lock"), path("ci/sub/packages.lock")) },
      hidden: -> { write "ci/.dockerignore", "x\n" },
    }
    changes.each do |kind, change|
      teardown
      setup
      before = digest
      change.call
      refute_equal before, digest, "#{kind} must change the digest"
    end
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
    assert_equal ["docker", "tag", PINNED, "gemma-ci"], @commands.last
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

  def test_publish_builds_and_pushes_new_content
    assert_equal PINNED, image(failing: "pull").publish
    assert_equal %w[pull build push image], @commands.map { |command| command[1] }
    assert_includes @commands[1], "#{ToolchainImage::LABEL}=#{digest}"
  end

  def test_publish_keeps_the_image_that_already_exists
    assert_equal PINNED, image.publish
    assert_equal %w[pull image], @commands.map { |command| command[1] }
  end

  def test_publish_stops_when_the_push_fails
    error = assert_raises(ToolchainImage::Stop) { image(failing: %w[pull push]).publish }
    assert_match(/\ACommand failed: docker push/, error.message)
  end

  private

  def image(label: nil, failing: [])
    shell = lambda do |*command|
      @commands << command
      next [false, ""] if Array(failing).include?(command[1])

      output = command.include?("{{index .RepoDigests 0}}") ? "#{PINNED}\n" : "#{label}\n"
      [true, output]
    end
    ToolchainImage.new(@root, shell: shell, out: StringIO.new)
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
