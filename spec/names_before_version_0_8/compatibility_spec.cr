require "../spec_helper"

private PREVIOUS_CALLER = File.join(__DIR__, "before.cr.txt")
private CURRENT_CALLER  = File.join(__DIR__, "after.cr.txt")
private ROOT_DIRECTORY  = SnippetCompiler::REPOSITORY_ROOT

# Compare warning locations as well as counts. Two warnings on one call
# cannot compensate for a missing warning on another.
private def check_previous_caller(output : String) : Nil
  expected_by_line = Hash(Int32, String).new
  File.read(PREVIOUS_CALLER).lines.each_with_index do |line, index|
    if replacement = line.split("# => ", 2)[1]?
      expected_by_line[index + 1] = replacement.strip
    end
  end
  expected_by_line.size.should eq(242)
  location = 0
  output.each_line do |line|
    if match = line.match(/before\.cr\.txt:(\d+):\d+/)
      location = match[1].to_i
    elsif line.starts_with?("Warning:")
      target = expected_by_line.delete(location) || fail("Unexpected warning at #{location}: #{line}")
      line.should contain("Warning: Deprecated")
      line.should contain("Use `")
      line.should contain(target)
      line.should contain("` instead")
    end
  end
  expected_by_line.should be_empty
end

# Check declarations, not references in comments or migration messages.
# Substitute the guide's example field names in the macro templates.
private def migration_declarations(paths : Array(String)) : String
  source = paths.map do |path|
    File.read(path).lines.reject { |line| line.strip.starts_with?("#") || line.strip.starts_with?("@[") }.join("\n")
  end.join("\n")
  source = source.gsub(/getter\? (\w+)/) { |attribute| "#{attribute}?" }
  source = source.gsub("{{ singular.id }}", "document").gsub("{{ name_of_one_file }}", "document")
  source = source.gsub("{{ collection_name }}", "list_of_documents").gsub("{{ plural }}", "documents")
  source.gsub("{{ attachment_name.id }}", "photo") + source.gsub("{{ attachment_name.id }}", "documents")
end

private def documented_names(cell : String) : Array(String)
  cell.gsub(/\([^)]*\)/, "").split(/, | \/ | then | and /).compact_map do |part|
    label = part.strip.split(" ").first
    next if label.empty? || label.ends_with?(":")
    label.split(/::|\.|#/).last.split("[").first
  end
end

describe "Gemma 0.8 migration" do
  it "runs the prior caller with one migration warning at each annotated use" do
    output = IO::Memory.new
    status = Process.run("crystal-alpha", ["run", "--no-color", PREVIOUS_CALLER], output: output, error: output, chdir: ROOT_DIRECTORY)
    fail(output.to_s) unless status.success?
    check_previous_caller(output.to_s)
  end

  it "runs the current caller without warnings" do
    result = SnippetCompiler.run(File.read(CURRENT_CALLER))
    result.succeeded?.should be_true, result.summary
  end

  it "checks both sides of every upgrade table row against live declarations and type-checks the old calls" do
    guide = File.read(File.join(ROOT_DIRECTORY, "UPGRADE-0.8.md"))
    paths = Dir.glob(File.join(ROOT_DIRECTORY, "src", "**", "*.cr"))
    previous = migration_declarations(paths.select(&.includes?("names_before_version_0_8/")))
    current = migration_declarations(paths.reject(&.includes?("names_before_version_0_8/")))
    changes, inventory = guide.split("## 11. Other 0.7 declarations", 2)
    inventory_rows = inventory.lines.select(&.starts_with?("| `"))
    inventory_rows.size.should eq(48)
    inventory_rows.each do |row|
      fields = row.split("|")
      fields.size.should eq(5)
      fields[1].strip.size.should be > 2
      fields[2].strip.size.should be > 2
      fields[3].strip.size.should be > 30
    end
    rows = changes.lines.select(&.starts_with?("| `"))
    rows.size.should eq(158)
    rows.each do |row|
      columns = row.split("`")
      if row.includes?("Migration note:")
        row.split("Migration note:").last.strip.size.should be > 30
        next
      end
      { {columns[1], previous}, {columns[3], current} }.each do |label, declarations|
        documented_names(label).each do |identifier|
          identifier = "initialize" if identifier == "new" && declarations == current
          token = Regex.escape(identifier)
          pattern = /(^|\n)\s*(?:(?:abstract )?(?:def (?:self\.)?|macro |alias |class |module |struct |enum |getter\?? |property\?? )#{token}([^\w?!]|$)|#{token}\s*=)/
          fail("Missing #{identifier} in #{row}") unless declarations.matches?(pattern)
        end
      end
    end
    result = SnippetCompiler.check(File.read(PREVIOUS_CALLER))
    fail(result.summary) unless result.exit_code == 0
  end
end
