require "./spec_helper"

# Every case starts with fresh Grant objects, rows and memory stores. Replaying
# each prefix lets a real outer transaction commit, even between two moves.
class AttachmentWalk
  DEPTH = 3_u8

  enum Move
    Assign
    Remove
    Save
    Stop
    Reload
    Dup
    Clone
    Destroy
    BeginJoinable
    BeginNonJoinable
    Commit
    Rollback
  end

  record Step, move : Move, actor : UInt8 = 0_u8
  alias FileRef = Gemma::StoredFile
  alias Storage = Hash(String, Bytes)

  record Column, cover : FileRef?, pages : Array(FileRef) do
    def ids : Array(String)
      ([cover] + pages).compact.map(&.storage_location)
    end
  end

  record State, id : Int64?, column : Column, visible : Column,
    cover_dirty : Bool, pages_dirty : Bool, destroyed : Bool, fresh : Bool

  record Facts, objects : Array(State), rows : Hash(Int64, Column), stored : Storage, cached : Storage

  PRESENT     = "Every file named by a committed row or a row that rollback can restore exists."
  LIVE        = "Every stored file belongs to a row, a rollback snapshot or an unsettled promotion."
  OWNER       = "Two different records never name the same file."
  RELEASE     = "Releasing an inner transaction keeps the outer transaction's original files until commit."
  RESTORE     = "Rollback restores the rows, files and affected records from the transaction boundary."
  INDEPENDENT = "Changing a copy leaves the other objects' attachment states alone."
  STALE       = "A stale attachment save returns false with the field error and leaves rows, records and files alone."
  RELOAD      = "Reload shows the current row, clears pending changes and releases owned drafts."
  STOP        = "A stopped save restores the record, row and files exactly, including the pending upload."
  CACHE       = "Replacing or removing an owned draft releases its cached file."
  CONFLICT    = "was changed by someone else; reload and try again"

  @list_of_books = [] of AttachmentRecord
  @list_of_promotions = [] of Set(String)
  @list_of_frames = [] of Facts
  @list_of_writes = [] of Array(UInt8)
  @list_of_steps = [] of Step
  @list_of_choices = [] of Step
  @witness = {} of String => String
  @cases = 0_u32
  @checks = 0_u32
  @cursor = 0_u8
  @start = ""

  def run : Nil
    started = Time.instant
    {false, true}.each { |pair| extend_trace([] of Step, pair) }
    exhaustive = @cases

    # Continue past the depth bound to observe release, rollback, stale
    # writes and the retry. Each path uses the same interpreter and rules.
    levels = {Move::BeginJoinable, Move::BeginNonJoinable}
    levels.each do |outer|
      levels.each do |inner|
        {Move::Assign, Move::Remove, Move::Destroy}.each do |change|
          trace = [Step.new(outer), Step.new(inner), Step.new(change)]
          trace << Step.new(:save) unless change.destroy?
          replay(trace + [Step.new(:commit), Step.new(:rollback)], true)
          replay(trace + [Step.new(:commit), Step.new(:commit)], true)
          replay(trace + [Step.new(:rollback), Step.new(:commit)], true)
        end
      end
    end
    replay([Step.new(:begin_joinable), Step.new(:assign), Step.new(:save),
            Step.new(:reload, 1_u8), Step.new(:assign, 1_u8), Step.new(:save, 1_u8),
            Step.new(:reload), Step.new(:rollback), Step.new(:save)], true)
    replay([Step.new(:assign), Step.new(:begin_joinable), Step.new(:save), Step.new(:rollback)], false)
    replay([Step.new(:assign), Step.new(:begin_non_joinable), Step.new(:save), Step.new(:rollback)], false)
    replay([Step.new(:assign), Step.new(:save), Step.new(:assign, 1_u8), Step.new(:save, 1_u8)], true)
    replay([Step.new(:remove), Step.new(:save), Step.new(:assign, 1_u8), Step.new(:save, 1_u8)], true)
    replay([Step.new(:assign), Step.new(:save), Step.new(:reload, 1_u8), Step.new(:save, 1_u8)], true)
    replay([Step.new(:assign), Step.new(:stop), Step.new(:save)], true)
    replay([Step.new(:dup), Step.new(:save, 1_u8), Step.new(:destroy, 1_u8)], false)
    replay([Step.new(:assign), Step.new(:clone), Step.new(:remove, 1_u8)], false)
    seconds = (Time.instant - started).total_seconds
    STDOUT.puts "\nAttachment walk depth #{DEPTH}, #{exhaustive} exhaustive + #{@cases - exhaustive} directed cases, #{@checks} steps in #{seconds.round(3)} seconds"
    @witness.each { |rule, path| STDOUT.puts "  #{rule}  #{path}" }
    @witness.keys.should be_empty, "Broken rules: #{@witness.keys.join(" ")}"
  end

  private def extend_trace(path : Array(Step), pair : Bool) : Nil
    replay(path, pair)
    return if path.size == DEPTH
    @list_of_choices.each { |step| extend_trace(path + [step], pair) }
  end

  private def replay(path : Array(Step), pair : Bool) : Nil
    reset_attachment_records
    first = saved_attachment_record
    @list_of_books = [first]
    if pair
      @list_of_books << AttachmentRecord.find!(first.id)
      @list_of_books << saved_attachment_record
    end
    @start = pair ? "two rows" : "one row"
    @list_of_steps = path
    @cursor = 0_u8
    @cases += 1 unless path.empty?
    play(snapshot)
    raise "Trace ended early" unless @cursor == path.size
    raise "Unbalanced transaction" unless @list_of_frames.empty?
  end

  # A prefix can end inside a block. Capture its legal successors before
  # rolling the fixture back. That cleanup is outside the requested trace.
  private def play(before : Facts) : Move?
    while step = @list_of_steps[@cursor]?
      @cursor += 1
      move = step.move
      return move if move.commit? || move.rollback?
      if move.begin_joinable? || move.begin_non_joinable?
        after = transaction(move, before)
        return unless after
      else
        after = apply(step, before)
      end
      check_files(after)
      before = after
    end
    @list_of_choices = choices(before) if @cursor < DEPTH
    nil
  end

  private def transaction(move : Move, before : Facts) : Facts?
    closing = nil
    @list_of_promotions << Set(String).new
    @list_of_frames << before
    @list_of_writes << [] of UInt8
    AttachmentRecord.transaction(requires_new: true, joinable: move.begin_joinable?) do
      opened = snapshot
      check_files(opened)
      closing = play(opened)
      raise Grant::Transaction::Rollback.new unless closing == Move::Commit
    end
    promoted = @list_of_promotions.pop
    @list_of_frames.pop
    writes = @list_of_writes.pop
    return unless closing
    after = snapshot
    if closing == Move::Rollback
      check_rollback(before, after, writes)
    elsif parent = @list_of_writes.last?
      @list_of_promotions.last.concat(promoted)
      parent.concat(writes)
      check(RELEASE, (before.stored.keys - after.stored.keys).empty?)
    end
    after
  end

  private def check_rollback(before : Facts, after : Facts, writes : Array(UInt8)) : Nil
    check(RESTORE, before.rows == after.rows && before.stored == after.stored)
    # A draft that never reached save is an ordinary unsaved edit.
    return if writes.empty?
    restored = writes.all? do |index|
      prior = before.objects[index]
      current = after.objects[index]
      current.column == prior.column && current.destroyed == prior.destroyed && current.fresh == prior.fresh &&
        current.visible.ids.all? { |id| after.cached.has_key?(id) || after.stored.has_key?(id) }
    end
    check(RESTORE, restored && before.cached.all? { |id, bytes| after.cached[id]? == bytes })
  end

  # Two rows and up to three handles. Start with one record and two spare
  # handles for copy moves, or both rows and a second load of the first.
  private def choices(facts : Facts) : Array(Step)
    result = [] of Step
    Move.values.each do |move|
      if move.begin_joinable? || move.begin_non_joinable?
        result << Step.new(move) if @list_of_frames.size < 2
      elsif move.commit? || move.rollback?
        result << Step.new(move) unless @list_of_frames.empty?
      else
        facts.objects.each_with_index do |state, index|
          result << Step.new(move, index.to_u8) if allowed?(move, state, facts)
        end
      end
    end
    result
  end

  private def allowed?(move : Move, state : State, facts : Facts) : Bool
    return false if state.destroyed
    return move.assign? || move.remove? || move.save? if state.fresh
    return false unless facts.rows.has_key?(state.id)
    return state.cover_dirty if move.stop?
    return facts.objects.size < 3 if move.clone?
    return facts.objects.size < 3 && facts.rows.size < 2 && facts.objects.none?(&.fresh) if move.dup?
    true
  end

  private def perform(step : Step) : Bool
    index = step.actor
    book = @list_of_books[index]
    accepted = false
    case step.move
    when .assign?
      book.cover = IO::Memory.new("cover #{@cursor}")
      book.add_page(IO::Memory.new("page #{@cursor}"))
    when .remove?
      book.cover = nil
      book.remove_all_pages
    when .save?
      accepted = book.save
      @list_of_writes.last?.try(&.push(index)) if accepted
    when .stop?
      book.halt_update = true
      accepted = book.save
      book.halt_update = false
    when .reload?
      book.reload
    when .dup?
      @list_of_books << book.dup
    when .clone?
      @list_of_books << book.clone
    when .destroy?
      book.destroy!
      @list_of_writes.last?.try(&.push(index))
    else
      raise "Expected a record move"
    end
    accepted
  end

  private def apply(step : Step, before : Facts) : Facts
    index = step.actor
    state = before.objects[index]
    accepted = perform(step)
    after = snapshot
    current = after.objects[index]
    before.objects.each_with_index do |other, position|
      check(INDEPENDENT, other == after.objects[position]) unless position == index
    end
    case step.move
    when .assign?, .remove?
      check(CACHE, discarded?(state, current, after))
    when .stop?
      check(STOP, !accepted && before == after)
    when .save?
      check_save(before, after, index, accepted)
    when .reload?
      check(RELOAD, refreshed?(state, current, after))
    when .clone?
      twin = after.objects.last
      expected = state.visible.ids.map { |id| before.cached[id]? || before.stored[id]? }
      actual = twin.visible.ids.map { |id| after.cached[id]? || after.stored[id]? }
      check(INDEPENDENT, state.copy_with(visible: twin.visible) == twin && expected == actual)
    end
    after
  end

  private def check_save(before : Facts, after : Facts, index : UInt8, accepted : Bool) : Nil
    state = before.objects[index]
    row = before.rows[state.id]?
    if accepted && (promotions = @list_of_promotions.last?)
      promotions.concat(after.objects[index].column.ids - state.column.ids)
    end
    check(STOP, before == after) unless accepted
    return unless row && state.column != row && (state.cover_dirty || state.pages_dirty)
    field = state.column.cover != row.cover ? :cover : :pages
    check(STALE, !accepted && @list_of_books[index].errors[field] == [CONFLICT] && before == after)
  end

  private def refreshed?(state : State, current : State, after : Facts) : Bool
    row = after.rows[state.id]?
    current.visible == row && current.column == row && !current.cover_dirty && !current.pages_dirty && discarded?(state, current, after)
  end

  private def discarded?(prior : State, current : State, after : Facts) : Bool
    (prior.visible.ids - current.visible.ids).none? { |id| after.cached.has_key?(id) }
  end

  private def snapshot : Facts
    objects = @list_of_books.map do |book|
      State.new(book.id, column(book), Column.new(book.cover, book.list_of_pages),
        book.has_cover_changed?, book.have_pages_changed?, book.destroyed?, book.new_record?)
    end
    rows = {} of Int64 => Column
    AttachmentRecord.all.to_a.each do |row|
      id = row.id || raise "Persisted row without an id"
      rows[id] = column(row)
    end
    Facts.new(objects, rows, memory_storage("permanent").contents_by_storage_location, memory_storage("temporary").contents_by_storage_location)
  end

  private def column(book : AttachmentRecord) : Column
    Column.new(book.cover_data, book.pages_data.try(&.dup) || [] of FileRef)
  end

  private def check_files(now : Facts) : Nil
    @checks += 1
    live = [] of String
    (@list_of_frames + [now]).each do |version|
      seen = [] of String
      version.rows.each_value do |column|
        ids = column.ids
        check(OWNER, (seen & ids).empty?)
        seen.concat(ids)
      end
      live.concat(seen)
    end
    check(PRESENT, (live - now.stored.keys).empty?)
    @list_of_promotions.each { |promotions| live.concat(promotions) }
    check(LIVE, (now.stored.keys - live).empty?)
  end

  private def check(rule : String, holds : Bool) : Nil
    return if holds
    moves = @list_of_steps.first(@cursor).map { |step| "#{step.move}(#{step.actor})" }.join(" → ")
    path = "#{@start}, #{moves}"
    earlier = @witness[rule]?
    @witness[rule] = path unless earlier && earlier.size <= path.size
  end
end

describe "Grant attachment proof" do
  it "keeps every attachment rule through the bounded walk" do
    raise "Expected Grant's SQLite engine" unless Grant.settings.sqlite_engine == :grant
    AttachmentWalk.new.run
  end
end
