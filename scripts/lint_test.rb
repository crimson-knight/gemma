# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "tmpdir"

class LintTest < Minitest::Test
  def test_changed_line_fails_only_for_a_blocking_finding
    Dir.mktmpdir("gemma-lint") do |root|
      FileUtils.cp(File.expand_path("../shard.yml", __dir__), root)
      Dir.mkdir(File.join(root, "src"))
      file = File.join(root, "src/example.cr")
      File.write(file, "class Example\nend\n")
      git(root, "init", "-q")
      git(root, "add", "shard.yml", "src/example.cr")
      git(root, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
          "commit", "-qm", "Base")
      base = git(root, "rev-parse", "HEAD").strip

      File.write(file, "class Example\n  def value : String\n    \"value\"\n  end\nend\n")
      output, status = lint(root, base)
      assert_equal 0, status.exitstatus, output
      assert_includes output, "0 issues (0 blocking, 0 advisory)"

      File.write(file, File.read(file).sub('"value"', 'ENV["OPTION"]'))
      output, status = lint(root, base)
      assert_equal 1, status.exitstatus, output
      assert_includes output, "src/example.cr:3:5 [blocking] library/environment-read"
    end
  end

  private

  def git(root, *args)
    output, status = Open3.capture2e("git", "-C", root, *args)
    assert status.success?, output
    output
  end

  def lint(root, base)
    if (image = ENV["GEMMA_CI_IMAGE"] || ENV["GEMMA_LINT_IMAGE"])
      Open3.capture2e("docker", "run", "--rm", "-v", "#{root}:/app", image,
                      "amber-lsp", "check", "--since", base, "--root", "/app")
    else
      Open3.capture2e("amber-lsp", "check", "--since", base, "--root", root, chdir: root)
    end
  end
end
