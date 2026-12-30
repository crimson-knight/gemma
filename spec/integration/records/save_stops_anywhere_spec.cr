require "./spec_helper"

# One save, taken through its real order of moves. After every move the program
# may stop, the power may fail, the connection may be lost, COMMIT may fail with
# its connection open, the storage or the database may refuse, or a second saver
# may save the same record. The choices come from
# `Gemma::Grant::ProtectAttachedFiles`, which the running code asks too.
module SaveStopsAnywhere
  extend self

  RULES = Gemma::Grant::ProtectAttachedFiles

  EXISTS    = "Every file a committed row names exists, complete."
  ONE_WINS  = "Of two savers of one record, one save wins whole and the other is told."
  DRAFT     = "A save that did not win keeps its draft."
  NO_EXCESS = "When the outcome is known and storage works, every file belongs to the row."
  ENDS      = "A save that nothing disturbs is stored."
  ANSWER    = "A save that is undone never answers true, and one that is stored does."

  # Files are bits, so a set of files is one number.
  NONE   = 0_u8
  OLD    = 1_u8
  FIRST  = 2_u8
  RETRY  = 4_u8
  THEIRS = 8_u8

  enum Change
    Create
    Replace
    Remove
    Delete
    RetitleEveryColumn
    RetitleOneColumn

    def uploads? : Bool
      create? || replace?
    end

    def edits_the_attachment? : Bool
      uploads? || remove?
    end
  end

  # What the program is about to do. The names follow the running code.
  enum Step
    CompareWithRow
    CopyToPermanent
    FinishCopy
    FlushToDisk
    WriteRow
    SendCommit
    HearAnswer
    DeleteReplacedFile
    DeleteDraft
    Undo
    Stored
    Refused
    Undone
  end

  enum Event
    ProgramStops
    PowerFails
    ConnectionIsLost
    AnswerTimesOut
    CommitArrivesLate
    ClientFailsAfterCommit
    DatabaseRefusesCommit
    DatabaseEndsTransaction
    BlockRaises
    BlockRaisesAfterSchemaChange
    AppHandlesTheError
    StorageRefuses
    DatabaseRefuses
    SecondSaverSaves
    SaverTriesAgain
  end

  # Why a save is undone.
  enum Reason
    None
    RowWasNotWritten
    SavepointWasUndone
    BlockRaised
    DatabaseEndedTransaction
    ConnectionWasLost
    AnswerTimedOut
    CommitIsLate
    ClientFailed
    CommitWasRefused
    # MySQL committed the transaction at a schema change, and then its block raised.
    SchemaChangeCommitted

    # The program cannot tell whether the row is stored.
    def result_is_unknown? : Bool
      self >= Reason::ConnectionWasLost
    end
  end

  enum Fault
    None
    DeleteWhenAnswerIsLost
    DeleteWhenAnswerTimesOut
    DeleteWhenCommitIsLate
    DeleteWhenClientFails
    TakeARefusalForSuccess
    DeleteBeforeTheRowIsUndone
    DeleteAfterSchemaChange
    AnswerTrueWhenTheAppHandlesTheError
    KeepWhenSavepointIsUndone
    KeepWhenBlockRaised
    KeepWhenDatabaseEndedTransaction
    SkipFlush
    CompareOnlyEditedColumns
    SkipComparison
    ReleaseRowAfterComparison
    CommitBeforeCopyIsComplete
    DeleteReplacedFileBeforeCommit
    DeleteDraftBeforeCommit
    CommitOnlyInMemory

    # The one reason for which this fault takes the wrong decision.
    def wrong_about : Reason?
      case self
      when .delete_when_answer_is_lost?           then Reason::ConnectionWasLost
      when .delete_when_answer_times_out?         then Reason::AnswerTimedOut
      when .delete_when_commit_is_late?           then Reason::CommitIsLate
      when .delete_when_client_fails?             then Reason::ClientFailed
      when .keep_when_savepoint_is_undone?        then Reason::SavepointWasUndone
      when .keep_when_block_raised?               then Reason::BlockRaised
      when .keep_when_database_ended_transaction? then Reason::DatabaseEndedTransaction
      end
    end
  end

  record Facts,
    change : Change,
    step : Step = Step::CompareWithRow,
    # The committed row: the file it names, and whether it exists.
    row_file : UInt8 = OLD,
    row_exists : Bool = true,
    # The row and file to return to when a commit was not on the disk.
    row_file_on_disk : UInt8 = OLD,
    # Files in permanent storage by how far they got.
    partial : UInt8 = NONE,
    in_memory : UInt8 = NONE,
    on_disk : UInt8 = OLD,
    draft : Bool = false,
    own : UInt8 = FIRST,
    row_locked : Bool = false,
    running : Bool = true,
    reason : Reason = Reason::None,
    # The server has a COMMIT that nobody waits for any more.
    commit_is_on_its_way : Bool = false,
    # Grant sees no error when the app handles it.
    app_handled_the_error : Bool = false,
    answered_true : Bool = false,
    may_have_leftovers : Bool = false,
    disturbed : Bool = false,
    second_saver_waits : Bool = true,
    overwrote_other_save : Bool = false do
    def complete : UInt8
      in_memory | on_disk
    end

    def everything : UInt8
      partial | complete
    end

    def without(file : UInt8) : self
      copy_with(partial: partial & ~file, in_memory: in_memory & ~file, on_disk: on_disk & ~file)
    end

    def ended? : Bool
      step.stored? || step.refused? || step.undone?
    end

    # The database has nothing of this save that could survive its end.
    def before_commit? : Bool
      step <= Step::SendCommit
    end
  end

  def first_facts(change : Change) : Facts
    return Facts.new(change, row_file: NONE, row_exists: false, row_file_on_disk: NONE, on_disk: NONE, draft: true, second_saver_waits: false) if change.create?
    Facts.new(change, draft: change.uploads?)
  end

  # The one move the program makes from here.
  def advance(facts : Facts, fault : Fault) : Facts
    case facts.step
    when .compare_with_row?                                               then compare(facts, fault)
    when .copy_to_permanent?, .finish_copy?, .flush_to_disk?, .write_row? then advance_write(facts, fault)
    when .send_commit?                                                    then commit(facts, fault)
    when .hear_answer?                                                    then facts.copy_with(step: Step::DeleteReplacedFile)
    when .delete_replaced_file?                                           then delete_replaced(facts).copy_with(step: Step::DeleteDraft)
    when .delete_draft?                                                   then facts.copy_with(draft: false, answered_true: RULES.answer_of_save(true, false), step: Step::Stored)
    when .undo?                                                           then undo(facts, fault)
    else                                                                       facts
    end
  end

  private def advance_write(facts : Facts, fault : Fault) : Facts
    case facts.step
    when .copy_to_permanent?
      following = fault.commit_before_copy_is_complete? ? Step::WriteRow : Step::FinishCopy
      facts.copy_with(partial: facts.partial | facts.own, step: following)
    when .finish_copy?
      following = fault.skip_flush? ? Step::WriteRow : Step::FlushToDisk
      facts.copy_with(partial: facts.partial & ~facts.own, in_memory: facts.in_memory | facts.own, step: following)
    when .flush_to_disk?
      facts.copy_with(in_memory: facts.in_memory & ~facts.own, on_disk: facts.on_disk | facts.own, step: Step::WriteRow)
    when .write_row?
      facts = delete_replaced(facts) if fault.delete_replaced_file_before_commit?
      facts = facts.copy_with(draft: false) if fault.delete_draft_before_commit?
      facts.copy_with(row_locked: true, step: Step::SendCommit)
    else raise "Expected a file or row write"
    end
  end

  private def compare(facts : Facts, fault : Fault) : Facts
    change = facts.change
    following = change.uploads? ? Step::CopyToPermanent : Step::WriteRow
    return facts.copy_with(row_locked: true, step: following) if change.delete?
    writes_every_column = change.retitle_every_column? && !fault.compare_only_edited_columns?
    return facts.copy_with(step: following) unless RULES.must_compare?(change.edits_the_attachment?, writes_every_column)
    matches = facts.row_file == OLD || fault.skip_comparison?
    return facts.copy_with(step: Step::Refused) unless RULES.can_promote?(change.create?, matches)
    facts.copy_with(row_locked: !fault.release_row_after_comparison?, step: following)
  end

  # The server stores the row and lets the second saver in, before the program
  # has an answer.
  private def commit(facts : Facts, fault : Fault) : Facts
    written = case facts.change
              when .create?, .replace?    then facts.own
              when .remove?, .delete?     then NONE
              when .retitle_every_column? then OLD
              else                             facts.row_file
              end
    overwrote = facts.row_file != OLD && !facts.change.in?(Change::Create, Change::Delete, Change::RetitleOneColumn)
    facts.copy_with(
      row_file: written, row_exists: !facts.change.delete?,
      row_file_on_disk: fault.commit_only_in_memory? ? facts.row_file_on_disk : written,
      row_locked: false, overwrote_other_save: overwrote, step: Step::HearAnswer)
  end

  # A delete takes the file that the locked row names. The others replace the
  # file that their saver loaded.
  private def delete_replaced(facts : Facts) : Facts
    case facts.change
    when .create?, .retitle_every_column?, .retitle_one_column? then return facts
    when .delete?
      replaced = facts.second_saver_waits || (facts.everything & THEIRS) == NONE ? OLD : THEIRS
    else replaced = OLD
    end
    RULES.can_delete?(false, facts.own == replaced) ? facts.without(replaced) : facts
  end

  private def undo(facts : Facts, fault : Fault) : Facts
    reason = facts.reason
    # After a schema change the block raises too, in a transaction that is over.
    block_raised = reason.block_raised? || reason.schema_change_committed?
    was_open_until_then = !reason.schema_change_committed? || fault.delete_after_schema_change?
    ending = RULES.ending_of(!reason.row_was_not_written?, reason.savepoint_was_undone?, block_raised, was_open_until_then, reason.database_ended_transaction?)
    can_delete = RULES.can_delete_promoted?(ending)
    can_delete = !can_delete if fault.wrong_about == reason
    facts = delete_replaced(facts) if fault.take_a_refusal_for_success? && reason.commit_was_refused?
    leftovers = facts.may_have_leftovers || reason.result_is_unknown?
    save_was_undone = !fault.answer_true_when_the_app_handles_the_error?
    answered_true = RULES.answer_of_save(facts.app_handled_the_error, save_was_undone)
    facts = facts.copy_with(step: Step::Undone, row_locked: facts.commit_is_on_its_way, may_have_leftovers: leftovers, answered_true: answered_true)
    can_delete ? facts.without(facts.own) : facts
  end

  # What else can happen after a move. `nil` when it cannot happen here.
  def interrupt(facts : Facts, event : Event, fault : Fault) : Facts?
    case event
    when .second_saver_saves?    then second_save(facts)
    when .app_handles_the_error? then app_handles_the_error(facts, fault)
    when .storage_refuses?       then storage_refuses(facts)
    when .saver_tries_again?     then retry_save(facts)
    when .commit_arrives_late?
      return unless facts.commit_is_on_its_way
      commit(facts, fault).copy_with(commit_is_on_its_way: false, step: facts.step)
    when .power_fails?, .program_stops?                                        then interrupt_program(facts, event)
    when .connection_is_lost?, .answer_times_out?, .client_fails_after_commit? then interrupt_connection(facts, event)
    else                                                                            interrupt_write(facts, event, fault)
    end
  end

  private def interrupt_program(facts : Facts, event : Event) : Facts?
    case event
    when .power_fails?
      return if facts.partial == NONE && facts.in_memory == NONE && !facts.running && facts.row_file == facts.row_file_on_disk
      facts.copy_with(running: false, row_locked: false, partial: NONE, in_memory: NONE, row_file: facts.row_file_on_disk, commit_is_on_its_way: false, disturbed: true, second_saver_waits: false)
    when .program_stops?
      return if !facts.running
      facts.copy_with(running: false, row_locked: facts.commit_is_on_its_way, disturbed: true)
    end
  end

  private def interrupt_connection(facts : Facts, event : Event) : Facts?
    case event
    when .connection_is_lost?
      return if !facts.running || facts.step > Step::HearAnswer
      undo_because(facts, facts.step < Step::WriteRow ? Reason::RowWasNotWritten : Reason::ConnectionWasLost)
    when .answer_times_out?
      return if !facts.running
      return undo_because(facts, :answer_timed_out) if facts.step.hear_answer?
      undo_because(facts, :commit_is_late).copy_with(commit_is_on_its_way: true, row_locked: true) if facts.step.send_commit?
    when .client_fails_after_commit?
      undo_because(facts, :client_failed) if facts.running && facts.step.hear_answer?
    end
  end

  private def interrupt_write(facts : Facts, event : Event, fault : Fault) : Facts?
    return unless facts.running
    case event
    when .database_refuses?
      undo_because(facts, :savepoint_was_undone) if facts.step.write_row?
    when .database_refuses_commit?
      undo_because(facts, :commit_was_refused) if facts.step.send_commit?
    when .database_ends_transaction?
      undo_because(facts, :database_ended_transaction) if facts.step.write_row?
    when .block_raises?
      undo_because(facts, :block_raised) if facts.step.send_commit?
    when .block_raises_after_schema_change?
      undo_because(commit(facts, fault), :schema_change_committed) if facts.step.send_commit?
    end
  end

  private def retry_save(facts : Facts) : Facts?
    return if !facts.running || facts.commit_is_on_its_way || !facts.step.undone? || facts.own == RETRY || !facts.change.uploads?
    # A new record has no row to compare with, so its saver starts over.
    return if facts.change.create? && facts.row_exists
    facts.copy_with(own: RETRY, reason: Reason::None, app_handled_the_error: false, step: Step::CompareWithRow)
  end

  # A step of the save raised, and the app goes on to COMMIT.
  private def app_handles_the_error(facts : Facts, fault : Fault) : Facts?
    return if !facts.running || facts.step > Step::SendCommit
    # Without a file to undo there is no savepoint, so the row's write stands.
    unless facts.change.edits_the_attachment?
      return facts.step.send_commit? ? facts.copy_with(disturbed: true) : nil
    end
    return facts.without(facts.own).copy_with(disturbed: true) if fault.delete_before_the_row_is_undone? && facts.step.send_commit?
    reason = facts.step.send_commit? ? Reason::SavepointWasUndone : Reason::RowWasNotWritten
    undo_because(facts, reason).copy_with(app_handled_the_error: true)
  end

  private def undo_because(facts : Facts, reason : Reason) : Facts
    facts.copy_with(reason: reason, row_locked: false, disturbed: true, step: Step::Undo)
  end

  private def storage_refuses(facts : Facts) : Facts?
    return unless facts.running
    case facts.step
    when .copy_to_permanent?, .finish_copy?
      # A copy that failed leaves no permanent file behind.
      facts.without(facts.own).copy_with(row_locked: false, disturbed: true, step: Step::Undone)
    when .flush_to_disk?
      # The file already has its name when a folder fails to reach the disk.
      facts.copy_with(may_have_leftovers: true, row_locked: false, disturbed: true, step: Step::Undone)
    when .delete_replaced_file? then facts.copy_with(may_have_leftovers: true, step: Step::DeleteDraft)
    when .delete_draft?         then facts.copy_with(may_have_leftovers: true, answered_true: RULES.answer_of_save(true, false), step: Step::Stored)
    when .undo?                 then facts.copy_with(may_have_leftovers: true, row_locked: facts.commit_is_on_its_way, step: Step::Undone)
    end
  end

  # The second saver has loaded the row as it is now and saves a replacement
  # from start to end, once the row is free.
  private def second_save(facts : Facts) : Facts?
    return if !facts.second_saver_waits || facts.row_locked || !facts.row_exists
    replaced = facts.row_file
    facts.without(replaced).copy_with(
      on_disk: (facts.on_disk & ~replaced) | THEIRS, row_file: THEIRS, row_file_on_disk: THEIRS,
      disturbed: true, second_saver_waits: false)
  end

  private def lost_draft?(facts : Facts) : Bool
    facts.change.uploads? && !facts.draft && (facts.step.refused? || facts.step.undone? || facts.before_commit?)
  end

  def broken_rule(facts : Facts) : String?
    return ANSWER if facts.ended? && facts.answered_true != facts.step.stored?
    return EXISTS unless (facts.row_file & ~facts.complete) == NONE
    return ONE_WINS if facts.overwrote_other_save
    return DRAFT if lost_draft?(facts)
    return unless facts.ended? && facts.running
    return ENDS if !facts.disturbed && !facts.step.stored?
    NO_EXCESS if !facts.may_have_leftovers && facts.everything != facts.row_file
  end

  # What each planted fault breaks first.
  BROKEN_RULES = {
    Fault::DeleteWhenAnswerIsLost              => EXISTS,
    Fault::DeleteWhenAnswerTimesOut            => EXISTS,
    Fault::DeleteWhenCommitIsLate              => EXISTS,
    Fault::DeleteWhenClientFails               => EXISTS,
    Fault::TakeARefusalForSuccess              => EXISTS,
    Fault::DeleteBeforeTheRowIsUndone          => EXISTS,
    Fault::DeleteAfterSchemaChange             => EXISTS,
    Fault::AnswerTrueWhenTheAppHandlesTheError => ANSWER,
    Fault::KeepWhenSavepointIsUndone           => NO_EXCESS,
    Fault::KeepWhenBlockRaised                 => NO_EXCESS,
    Fault::KeepWhenDatabaseEndedTransaction    => NO_EXCESS,
    Fault::SkipFlush                           => EXISTS,
    Fault::CompareOnlyEditedColumns            => EXISTS,
    Fault::SkipComparison                      => ONE_WINS,
    Fault::ReleaseRowAfterComparison           => ONE_WINS,
    Fault::CommitBeforeCopyIsComplete          => EXISTS,
    Fault::DeleteReplacedFileBeforeCommit      => EXISTS,
    Fault::DeleteDraftBeforeCommit             => DRAFT,
    Fault::CommitOnlyInMemory                  => EXISTS,
  }

  record Tally, states : UInt32, moves : UInt32, leftovers : UInt32, seconds : Float64

  # Visits every reachable state. Returns the broken rule with the way to it, or
  # the size of the walk.
  def walk(fault : Fault) : Tally | {String, String}
    start = Time.instant
    queue = Change.values.map { |change| first_facts(change) }
    trail = queue.to_h { |facts| {facts, facts.change.to_s} }
    steps = Set(Step).new
    events = Set(Event).new
    moves = 0_u32
    leftovers = 0_u32
    cursor = 0_u32
    while facts = queue[cursor]?
      cursor += 1
      steps << facts.step
      leftovers += 1 if (facts.everything & ~facts.row_file) != NONE && (!facts.running || facts.ended?)
      following = Event.values.compact_map do |event|
        next unless result = interrupt(facts, event, fault)
        events << event
        {event.to_s, result}
      end
      following << {facts.step.to_s, advance(facts, fault)} if facts.running && !facts.ended?
      following.each do |name, result|
        moves += 1
        next if trail.has_key?(result)
        way = "#{trail[facts]}, #{name}"
        if rule = broken_rule(result)
          return {rule, way}
        end
        trail[result] = way
        queue << result
      end
    end
    steps.size.should eq(Step.values.size)
    events.size.should eq(Event.values.size)
    Tally.new(queue.size.to_u32, moves, leftovers, (Time.instant - start).total_seconds)
  end
end

describe SaveStopsAnywhere do
  it "has an expected answer for every planted fault" do
    SaveStopsAnywhere::BROKEN_RULES.keys.sort!.should eq(SaveStopsAnywhere::Fault.values.reject(&.none?))
  end

  it "keeps every rule whatever stops the save and whenever" do
    tally = SaveStopsAnywhere.walk(:none)
    fail "#{tally[0]} Broken after: #{tally[1]}" unless tally.is_a?(SaveStopsAnywhere::Tally)
    STDOUT.puts "\n#{tally.states} states, #{tally.moves} moves, #{tally.leftovers} ends with a file that no row names, in #{tally.seconds.round(4)} seconds"
    tally.leftovers.should be > 0
  end

  SaveStopsAnywhere::BROKEN_RULES.each do |fault, rule|
    it "names the rule that #{fault} breaks" do
      result = SaveStopsAnywhere.walk(fault)
      fail "Expected a broken rule" unless result.is_a?({String, String})
      STDOUT.puts "\n#{fault}: #{result[0]} After: #{result[1]}"
      result[0].should eq(rule)
    end
  end
end

# Walks the tree of two transactions. Each edge adds one fact to the history:
# a block opens, a file is saved, a block ends, or the app handles an error.
class WalkNestedTransactions
  RULES     = Gemma::Grant::ProtectAttachedFiles
  EXISTS    = SaveStopsAnywhere::EXISTS
  UNCHANGED = "A block leaves every transaction it did not open unchanged."
  UNDONE    = "After a plain rollback the new file is gone and its draft is there."

  # One bit per saved file. Both rows can be stored independently.
  OUTER = 1_u8
  INNER = 2_u8

  enum Nesting
    Joined
    Savepoint
    Independent
    OtherDatabase

    def shares_transaction? : Bool
      joined? || savepoint?
    end
  end

  enum Exit
    Commit
    Return
    Raise
    Rollback

    def rolls_back? : Bool
      raise? || rollback?
    end
  end

  enum Answer
    NoCommit
    Success
    Refusal
    LostAndStored
    LostAndAbsent

    def failed_commit? : Bool
      refusal? || lost_and_stored? || lost_and_absent?
    end
  end

  enum Fault
    None
    ReadStackAfterReturn
    MarkJoinedBlock
    DeleteAfterLostAnswer
    KeepAfterRollback
    DropDraft
  end

  record Facts, complete : UInt8 = 0_u8, drafts : UInt8 = 0_u8, stored : UInt8 = 0_u8,
    rolled_back : UInt8 = 0_u8, outer_was_marked : Bool = false

  getter states = 1_u16
  getter moves = 0_u16
  getter paths = 0_u16
  getter list_of_violations = Set(String).new

  def initialize(@fault : Fault = Fault::None)
  end

  # Branches only at a real COMMIT. Joined blocks and savepoints have no
  # independent answer, and a Rollback signal is swallowed by Grant.
  private def each_exit(real : Bool, & : Exit, Answer ->) : Nil
    Exit.values.each do |exit|
      if real && !exit.rolls_back?
        Answer.values.each { |answer| yield exit, answer unless answer.no_commit? }
      else
        yield exit, Answer::NoCommit
      end
    end
  end

  private def record_move(facts : Facts) : Facts
    @moves += 1
    @states += 1
    @list_of_violations << EXISTS unless (facts.stored & ~facts.complete).zero?
    @list_of_violations << UNCHANGED if facts.outer_was_marked
    @list_of_violations << UNDONE unless (facts.rolled_back & facts.complete).zero? && (facts.rolled_back & facts.drafts) == facts.rolled_back
    facts
  end

  private def save_file(facts : Facts, file : UInt8) : Facts
    record_move(facts.copy_with(complete: facts.complete | file, drafts: facts.drafts | file))
  end

  # The database's decision is independent of Gemma's evidence for deletion.
  private def settle_file(facts : Facts, files : UInt8, answer : Answer, marked : Bool, savepoint : Bool = false) : Facts
    stored = answer.success? || answer.lost_and_stored?
    facts = record_move(facts.copy_with(stored: facts.stored | files)) if stored
    return record_move(facts.copy_with(drafts: facts.drafts & ~files)) if answer.success?
    ending = RULES.ending_of(true, savepoint, marked, marked, false)
    delete = RULES.can_delete_promoted?(ending)
    delete = true if @fault.delete_after_lost_answer? && answer.lost_and_stored?
    delete = false if @fault.keep_after_rollback? && answer.no_commit?
    drafts = @fault.drop_draft? ? facts.drafts & ~files : facts.drafts
    rolled_back = answer.no_commit? ? facts.rolled_back | files : facts.rolled_back
    record_move(facts.copy_with(complete: delete ? facts.complete & ~files : facts.complete, drafts: drafts, rolled_back: rolled_back))
  end

  private def settle_inner(facts : Facts, nesting : Nesting, exit : Exit, answer : Answer) : Facts
    files = facts.complete & INNER
    if nesting.shares_transaction?
      # Joining leaves even a Rollback's writes for the outer transaction.
      return settle_file(facts, files, answer, false, savepoint: true) if nesting.savepoint? && exit.rolls_back?
      return record_move(facts)
    end

    marked = exit.rolls_back? && RULES.can_mark_block?(false, true)
    facts = settle_file(facts, files, answer, marked)
    return facts unless exit.return? && answer.failed_commit?
    # The captured state is closed. A fresh stack lookup instead sees the
    # outer state, which was never the enclosing state on another database.
    reads_parent = @fault.read_stack_after_return?
    same_as_enclosing = reads_parent && nesting.independent?
    changed = RULES.can_mark_block?(same_as_enclosing, reads_parent)
    record_move(facts.copy_with(outer_was_marked: changed))
  end

  private def settle_outer(facts : Facts, nesting : Nesting, exit : Exit, answer : Answer) : Nil
    files = facts.complete & (nesting.shares_transaction? ? OUTER | INNER : OUTER)
    files &= ~facts.rolled_back
    marked = facts.outer_was_marked || (exit.rolls_back? && RULES.can_mark_block?(false, true))
    settle_file(facts, files, answer, marked)
    @paths += 1
  end

  private def end_inner(facts : Facts, nesting : Nesting, exit : Exit, answer : Answer) : Nil
    facts = settle_inner(facts, nesting, exit, answer)
    if exit.raise? || answer.failed_commit?
      settle_outer(facts, nesting, Exit::Raise, Answer::NoCommit)
      facts = record_move(facts) # The app catches the error and continues.
    end
    each_exit(true) { |ending, result| settle_outer(facts, nesting, ending, result) }
    return unless (facts.complete & OUTER).zero?
    later = save_file(facts, OUTER)
    each_exit(true) { |ending, result| settle_outer(later, nesting, ending, result) }
  end

  # Visits both orders of the saves and both single-save cases, including
  # a save of the outer model while the other database is on top.
  def walk_paths : Nil
    [Facts.new, save_file(Facts.new, OUTER)].each do |before|
      Nesting.values.each do |nesting|
        shared = nesting.shares_transaction?
        mark = RULES.can_mark_block?(shared, true) || @fault.mark_joined_block?
        opened = record_move(before.copy_with(outer_was_marked: shared && mark))
        list_of_saves = [opened, save_file(opened, INNER)]
        if nesting.other_database? && before.complete.zero?
          inner_first = list_of_saves.last
          outer_first = save_file(opened, OUTER)
          list_of_saves << outer_first
          list_of_saves << save_file(inner_first, OUTER)
          list_of_saves << save_file(outer_first, INNER)
        end
        list_of_saves.each do |saved|
          each_exit(!shared) { |exit, answer| end_inner(saved, nesting, exit, answer) }
        end
      end
    end
  end
end

describe WalkNestedTransactions do
  it "keeps stored files, transaction ownership and rollback drafts in every order" do
    start = Time.instant
    walk = WalkNestedTransactions.new
    walk.walk_paths
    seconds = (Time.instant - start).total_seconds
    STDOUT.puts "\nNested: #{walk.states} states, #{walk.moves} moves, #{walk.paths} paths in #{seconds} seconds"
    walk.list_of_violations.should be_empty
    # Each shared level has 6 save orders × 4 exits × 10 outer endings,
    # plus 4 propagated raises. Independent levels have 10 exits including
    # 7 errors. The other database adds 3 orders with an outer save inside.
    walk.paths.should eq(2_065_u16)
  end

  {
    WalkNestedTransactions::Fault::ReadStackAfterReturn  => [WalkNestedTransactions::UNCHANGED, WalkNestedTransactions::EXISTS],
    WalkNestedTransactions::Fault::MarkJoinedBlock       => [WalkNestedTransactions::UNCHANGED, WalkNestedTransactions::EXISTS],
    WalkNestedTransactions::Fault::DeleteAfterLostAnswer => [WalkNestedTransactions::EXISTS],
    WalkNestedTransactions::Fault::KeepAfterRollback     => [WalkNestedTransactions::UNDONE],
    WalkNestedTransactions::Fault::DropDraft             => [WalkNestedTransactions::UNDONE],
  }.each do |fault, rules|
    it "names the rules broken by #{fault}" do
      walk = WalkNestedTransactions.new(fault)
      walk.walk_paths
      STDOUT.puts "\n#{fault}: #{walk.list_of_violations.join(" ")}"
      walk.list_of_violations.should eq(rules.to_set)
    end
  end
end
