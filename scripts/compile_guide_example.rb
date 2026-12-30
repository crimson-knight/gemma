# frozen_string_literal: true

require "tmpdir"
require "fileutils"

module CompileGuideExample
  def self.blocks(path, count)
    examples = File.read(path).scan(/^```crystal\n(.*?)^```[ \t]*$/m).flatten
    raise "#{path}: expected #{count} Crystal examples, found #{examples.size}" unless examples.size == count

    examples
  end

  def self.programs
    # spec/readme_examples_spec.cr runs the last three, which find missing files.
    connection, storage, model, save = blocks("GRANT_INTEGRATION.md", 7)
    uploader, validations = blocks("GRANT_COMPLETE_GUIDE.md", 2)
    # Use the integration guide's real model as context for the fragments.
    complete = model.sub("class User ", "class ValidatedUser ").sub(/  validates_.*\z/m, validations + "end\n")
    setup = connection + storage.gsub('require "gemma', 'require "../../src/gemma')
    programs = {"grant" => setup + model + save + uploader + complete}

    upgrade = blocks("UPGRADE-0.8.md", 5).map do |block|
      sides = block.split(/^# After[^\n]*\n/)
      raise "Expected before and after examples" unless sides.size == 2

      sides
    end
    %w[before after].each_with_index do |side, index|
      settings, disk, picture, list, rules = upgrade.map { |pair| pair.fetch(index) }
      programs[side] = setup + <<~CRYSTAL
        temporary = Gemma::Storage::Memory.new
        permanent = Gemma::Storage::Memory.new
        archive = Gemma::Storage::Memory.new
        io = IO::Memory.new
        #{settings}
        #{disk}
        class PictureUploader < Gemma::Uploader
        end
        #{model.split("  include").first}
        #{picture}
        #{list}
        #{rules}
        end
      CRYSTAL
    end
    programs
  end
end

if $PROGRAM_NAME == __FILE__
  FileUtils.mkdir_p(".cc")
  Dir.mktmpdir("guides-", ".cc") do |folder|
    CompileGuideExample.programs.each do |side, source|
      path = File.join(".cc", File.basename(folder), "#{side}.cr.txt")
      File.write(path, source)
      flags = side == "before" ? [] : ["--error-on-warnings"]
      system(*ARGV, "crystal-alpha", "build", "--no-codegen", "--no-color", *flags, path, exception: true)
      puts "Compiled #{side} examples"
    end
  end
end
