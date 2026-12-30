# frozen_string_literal: true

require "digest"
require "tmpdir"

abort "Apple silicon runner required" unless `uname -sm`.strip == "Darwin arm64"
root = Dir.mktmpdir("gemma-", ENV.fetch("RUNNER_TEMP"))
bin = File.join(root, "bin")
[
  ["crystal", "1.22.3-incremental-12", "crystal-alpha", root, "823b4904057da677415b4a15b3693a0999d657d2a0df2f411ff20551d8b01359"],
  ["shards", "2025.11.25.15", "minecart", bin, "1189c150d9e6f51ab15dec1e3b01a3202c88406155b1cb34a268f29f7453aea4"]
].each do |project, version, tool, target, checksum|
  archive = "#{tool}-darwin-arm64.tar.gz"
  url = "https://github.com/crimson-knight/#{project}/releases/download/v#{version}/#{archive}"
  path = File.join(root, archive)
  system("curl", "-fsSL", "--retry", "3", url, "-o", path, exception: true)
  abort "#{archive} checksum mismatch" unless Digest::SHA256.file(path).hexdigest == checksum

  puts "#{archive} SHA-256 verified"
  system("tar", "-xzf", path, "-C", target, exception: true)
end
File.symlink("crystal-alpha", File.join(bin, "crystal"))
File.symlink("shards-alpha", File.join(bin, "shards"))
File.open(ENV.fetch("GITHUB_PATH"), "a") { |file| file.puts bin }
File.open(ENV.fetch("GITHUB_ENV"), "a") { |file| file.puts "CRYSTAL=crystal-alpha" }
