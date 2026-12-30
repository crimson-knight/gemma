require "spec"
require "../../src/gemma"
require "../support/builders"
require "../support/known_defect"

# Observes deletion order inside cleanup, including a refused write.
private class WalkStore < Gemma::Storage::Memory
  property? refuse_upload = false
  property successor : String?

  def write_file(file_contents : IO, storage_location : String, metadata : Gemma::FileMetadata = Gemma::FileMetadata.new) : Nil
    raise IO::Error.new("Store refused promotion") if refuse_upload?
    super
  end

  def delete_file_at(storage_location : String) : Nil
    if expected = successor
      unless contents_by_storage_location.values.includes?(expected.to_slice)
        raise "A stored file may be deleted only after its successor is stored."
      end
    end
    super
  end
end

# Models files by their unique contents, independently of Gemma's random ids.
class AttacherWalk
  enum Move
    Assign
    Remove
    Promote
    FailedPromote
    Cleanup
  end

  DEPTH     = 5_u8
  STORED    = "Cleanup keeps only the latest stored file or honors removal."
  TEMPORARY = "Cleanup removes every cache upload this attacher made."
  ATTACHED  = "The attachment points to the latest assignment until removal."
  RETRY     = "A failed promotion keeps the stored file and the draft for retry."

  @current : String? = "original"
  @cached = false
  @list_of_stored = ["original", "other record"]
  @list_of_cached = ["other draft"]
  @store = WalkStore.new
  @attacher : Gemma::FileAttachment

  def initialize
    reset_storages
    Gemma.configure(&.permanent_storage=(@store))
    Gemma.upload_to_temporary_storage(fakeio("other draft"))
    Gemma.upload_to_permanent_storage(fakeio("other record"))
    @attacher = Gemma::FileAttachment.new(Gemma.upload_to_permanent_storage(fakeio("original")))
  end

  # Checks every prefix from fresh storage. Keeps the shortest witness per rule.
  def self.run : Hash(String, String)
    started = Time.instant
    cases = 0_u16
    witnesses = {} of String => String
    (DEPTH + 1).times do |depth|
      Move.values.each_repeated_permutation(depth) do |moves|
        walk = new
        moves.each_with_index { |move, index| walk.step(move, "draft #{index}") }
        walk.check(moves, witnesses)
        cases += 1
      end
    end
    seconds = (Time.instant - started).total_seconds
    STDOUT.puts "\nAttacher walk through depth #{DEPTH}, #{cases} cases in #{seconds.round(3)} seconds"
    witnesses.each { |rule, trace| STDOUT.puts "#{rule} #{trace}" }
    raise "Expected all 3,906 prefixes" unless cases == 3906
    witnesses
  ensure
    reset_storages
  end

  def step(move : Move, draft : String) : Nil
    case move
    in .assign?
      @list_of_cached.delete(@current) if @cached
      @attacher.attach_new_upload(fakeio(draft))
      @current = draft
      @cached = true
      @list_of_cached << draft
    in .remove?
      @list_of_cached.delete(@current) if @cached
      @attacher.replace_attached_file_with(nil)
      @current = nil
      @cached = false
    in .promote?
      @attacher.move_attached_file_to_permanent_storage if @attacher.is_file_in_temporary_storage?
      if @cached
        @list_of_stored << (@current || raise "Expected a draft")
        @cached = false
      end
    in .failed_promote?
      refuse_promotion
    in .cleanup?
      @store.successor = @current
      @attacher.store_permanently_and_delete_replaced_file
      @store.successor = nil
      @cached = false
      @list_of_cached = ["other draft"]
      @list_of_stored = ["other record"]
      if current = @current
        @list_of_stored << current
      end
    end
  end

  def check(moves : Array(Move), witnesses : Hash(String, String)) : Nil
    file = @attacher.attached_file
    actual = file.try(&.open_for_reading(&.gets_to_end))
    unless actual == @current && @attacher.is_file_in_temporary_storage? == @cached
      raise "#{ATTACHED} #{moves.join(" → ")}"
    end
    stored = @store.contents_by_storage_location.values.map { |bytes| String.new(bytes) }.sort!
    cached = memory_storage("temporary").contents_by_storage_location.values.map { |bytes| String.new(bytes) }.sort!
    unless (@list_of_stored - stored).empty? && (@list_of_cached - cached).empty?
      raise "Files must survive until their own cleanup. #{moves.join(" → ")} left #{stored} and #{cached}."
    end
    if stored != @list_of_stored.sort
      witnesses[STORED] ||= "#{moves.join(" → ")} left #{stored}, expected #{@list_of_stored.sort}."
    end
    if cached != @list_of_cached.sort
      witnesses[TEMPORARY] ||= "#{moves.join(" → ")} left #{cached}, expected #{@list_of_cached.sort}."
    end
  end

  private def refuse_promotion : Nil
    return unless @cached

    before = {@attacher.attached_file, @store.contents_by_storage_location, memory_storage("temporary").contents_by_storage_location}
    @store.refuse_upload = true
    begin
      @attacher.store_permanently_and_delete_replaced_file
      raise "Expected the store to refuse promotion"
    rescue error : IO::Error
      raise error unless error.message == "Store refused promotion"
    ensure
      @store.refuse_upload = false
    end
    raise RETRY unless before == {@attacher.attached_file, @store.contents_by_storage_location, memory_storage("temporary").contents_by_storage_location}
  end
end

describe Gemma::FileAttachment do
  describe "#promote_and_cleanup" do
    witnesses = {} of String => String
    before_all { witnesses = AttacherWalk.run }

    it "retires the original after two assignments and cleanup" do
      rule = AttacherWalk::STORED
      witnesses[rule]?.should be_nil, "#{rule} #{witnesses[rule]?}"
    end

    it "deletes every owned draft at cleanup and keeps unrelated files" do
      rule = AttacherWalk::TEMPORARY
      witnesses[rule]?.should be_nil, "#{rule} #{witnesses[rule]?}"
    end
  end
end
