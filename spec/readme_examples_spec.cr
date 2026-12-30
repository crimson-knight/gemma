require "./spec_helper"

private README_PATH = File.join(SnippetCompiler::REPOSITORY_ROOT, "README.md")

# Blocks after this marker need Grant and a database; their own probe
# compiles them.
private GRANT_MARKER = "compiled by spec/probes/json_any_probe_spec.cr"

# Names the README's fragments use without defining them.
private README_PRELUDE = <<-CRYSTAL
  record ReadmePart, file : File, filename : String?, headers : HTTP::Headers
  record ReadmeParams, files : Hash(String, ReadmePart)
  file = File.open(__FILE__)
  io = IO::Memory.new("readme")
  png = IO::Memory.new("readme")
  params = ReadmeParams.new({"avatar" => ReadmePart.new(file, "avatar.png", HTTP::Headers.new)})
  stored_file = Gemma::StoredFile.new("readme.png", "permanent")
  client = Gemma::Storage::S3::Client.new("us-east-2", "key", "secret")
  storage = Gemma::Storage::S3.new(bucket_name: "bucket_name", client: client)
  CRYSTAL

# Each fenced Crystal block of the README, numbered from 1, without the
# ones the Grant probe compiles.
private def readme_crystal_blocks : Array({Int32, String})
  readme = File.read(README_PATH)
  blocks = [] of {Int32, String}
  readme.scan(/```crystal\n(?<body>.*?)```/m).each_with_index do |match, index|
    preceding = readme[0, match.begin(0)].lines.last(3).join
    next if preceding.includes?(GRANT_MARKER)

    blocks << {index + 1, match["body"]}
  end
  blocks
end

# One program holding every block, each in its own module so their classes
# and locals stay apart, with the README's `require` lines hoisted.
private def readme_program(blocks : Array({Int32, String})) : String
  requires = Set{"require \"gemma\""}
  String.build do |program|
    bodies = blocks.map do |number, body|
      code = body.lines.reject do |line|
        if line.starts_with?("require ")
          requires << line.strip
          true
        end
      end
      "module ReadmeBlock#{number}\n#{README_PRELUDE}\n#{code.join("\n")}\nend\n"
    end
    requires.each { |line| program << line << '\n' }
    bodies.each { |body| program << body }
  end
end

describe "README" do
  it "has Crystal examples that type-check against this checkout (the Grant block has its own probe)" do
    blocks = readme_crystal_blocks
    blocks.size.should be > 10

    SnippetCompiler.check(readme_program(blocks)).should_succeed
  end
end

describe "GRANT_INTEGRATION.md" do
  it "connects SQLite so that a commit is on the disk before a replaced file goes" do
    guide = File.read(File.join(SnippetCompiler::REPOSITORY_ROOT, "GRANT_INTEGRATION.md"))
    connection = guide.match!(/^```crystal\n(.*?)^```/m)[1]
    with_file_system_storages do |folder|
      result = SnippetCompiler.run(<<-CRYSTAL)
        require "file_utils"
        Dir.mkdir_p(File.join(#{folder.inspect}, "db"))
        Dir.cd(#{folder.inspect})
        #{connection}
        primary = Grant::Connections["primary"] || raise "Expected a connection named primary"
        puts "synchronous is \#{primary[:writer].open { |database| database.scalar("PRAGMA synchronous") }}"
        CRYSTAL
      # SQLite answers 1 for "normal" and 2 for "full".
      result.output.should contain("synchronous is 2")
      result.exit_code.should eq(0)
    end
  end

  it "lists the records whose file is missing, and attaches the newer upload again" do
    guide = File.read(File.join(SnippetCompiler::REPOSITORY_ROOT, "GRANT_INTEGRATION.md"))
    model = guide.match!(/^```crystal\n(class User.*?)^```/m)[1]
    recovery = guide.match!(/^## Find records whose file is missing\n(.*)\z/m)[1]
    list_missing, list_unnamed, attach_again = recovery.scan(/^```crystal\n(.*?)^```/m).map(&.[1])
    with_file_system_storages do |folder|
      result = SnippetCompiler.run(<<-CRYSTAL)
        require "file_utils"
        require "grant"
        require "grant/adapter/sqlite/grant_engine"
        require "gemma"
        require "gemma/grant"
        Dir.cd(#{folder.inspect})
        Grant::Connections << Grant::Adapter::Sqlite.new(name: "primary", url: "sqlite3:./recovery.db")
        Gemma.configure do |config|
          config.temporary_storage = Gemma::Storage::FileSystem.new("uploads", subdirectory: "temporary")
          config.permanent_storage = Gemma::Storage::FileSystem.new("uploads", subdirectory: "permanent")
        end
        #{model}
        User.adapter.open(&.exec("CREATE TABLE users (id INTEGER PRIMARY KEY, first_name TEXT, avatar_data TEXT, documents_data TEXT)"))

        def png(note : String) : IO::Memory
          IO::Memory.new("\\x89PNG\\r\\n\\u001A\\n" + note)
        end

        whole = User.new(first_name: "Al")
        whole.avatar = png("whole")
        whole.save!
        damaged = User.new(first_name: "Jo")
        damaged.avatar = png("old avatar")
        damaged.add_document(IO::Memory.new("kept document"))
        damaged.add_document(IO::Memory.new("old document"))
        damaged.save!
        damaged.avatar.try(&.delete_from_storage)
        damaged.list_of_documents.last.delete_from_storage
        path_of_the_avatar = "uploads/permanent/newer-avatar"
        path_of_the_document = "uploads/permanent/newer-document"
        File.write(path_of_the_avatar, png("newer avatar").to_slice)
        File.write(path_of_the_document, "newer document")

        puts "MISSING"
        #{list_missing}
        puts "UNNAMED"
        #{list_unnamed}
        id_of_the_user = damaged.id
        #{attach_again}
        puts "REPAIRED"
        #{list_missing}
        saved = User.find!(damaged.id)
        puts saved.avatar.try(&.open_for_reading(&.gets_to_end)).to_s.includes?("newer avatar")
        puts saved.list_of_documents.map(&.open_for_reading(&.gets_to_end)).join(", ")
        puts "expected \#{damaged.avatar.try(&.storage_location)} \#{damaged.list_of_documents.last.storage_location}"
        CRYSTAL
      missing, rest = result.output.split("MISSING\n").last.split("UNNAMED\n")
      unnamed, repaired = rest.split("REPAIRED\n")
      lines = repaired.lines
      locations = lines.last.split.last(2)
      missing.lines.size.should eq(2)
      missing.lines.zip(locations) { |line, location| line.should start_with("User 2 misses #{location} (") }
      unnamed.lines.sort!.should eq(["uploads/permanent/newer-avatar", "uploads/permanent/newer-document"])
      lines[0...-1].should eq(["true", "kept document, newer document"])
      result.exit_code.should eq(0)
    end
  end
end
