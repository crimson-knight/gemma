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
    when .compare_with_row? then compare(facts, fault)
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
    when .send_commit?          then commit(facts, fault)
    when .hear_answer?          then facts.copy_with(step: Step::DeleteReplacedFile)
    when .delete_replaced_file? then delete_replaced(facts).copy_with(step: Step::DeleteDraft)
    when .delete_draft?         then facts.copy_with(draft: false, answered_true: RULES.answer_of_save(true, false), step: Step::Stored)
    when .undo?                 then undo(facts, fault)
    else                             facts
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
    when .second_saver_saves? then second_save(facts)
    when .power_fails?
      return if facts.partial == NONE && facts.in_memory == NONE && !facts.running && facts.row_file == facts.row_file_on_disk
      facts.copy_with(running: false, row_locked: false, partial: NONE, in_memory: NONE, row_file: facts.row_file_on_disk, commit_is_on_its_way: false, disturbed: true, second_saver_waits: false)
    when .program_stops?
      return if !facts.running
      facts.copy_with(running: false, row_locked: facts.commit_is_on_its_way, disturbed: true)
    when .connection_is_lost?
      return if !facts.running || facts.step > Step::HearAnswer
      undo_because(facts, facts.step < Step::WriteRow ? Reason::RowWasNotWritten : Reason::ConnectionWasLost)
    when .answer_times_out?
      return if !facts.running
      return undo_because(facts, :answer_timed_out) if facts.step.hear_answer?
      undo_because(facts, :commit_is_late).copy_with(commit_is_on_its_way: true, row_locked: true) if facts.step.send_commit?
    when .commit_arrives_late?
      return unless facts.commit_is_on_its_way
      commit(facts, fault).copy_with(commit_is_on_its_way: false, step: facts.step)
    when .client_fails_after_commit?
      undo_because(facts, :client_failed) if facts.running && facts.step.hear_answer?
    when .database_refuses?
      undo_because(facts, :savepoint_was_undone) if facts.running && facts.step.write_row?
    when .database_refuses_commit?
      undo_because(facts, :commit_was_refused) if facts.running && facts.step.send_commit?
    when .database_ends_transaction?
      undo_because(facts, :database_ended_transaction) if facts.running && facts.step.write_row?
    when .block_raises?
      undo_because(facts, :block_raised) if facts.running && facts.step.send_commit?
    when .block_raises_after_schema_change?
      undo_because(commit(facts, fault), :schema_change_committed) if facts.running && facts.step.send_commit?
    when .app_handles_the_error? then app_handles_the_error(facts, fault)
    when .storage_refuses?       then storage_refuses(facts)
    when .saver_tries_again?
      return if !facts.running || facts.commit_is_on_its_way || !facts.step.undone? || facts.own == RETRY || !facts.change.uploads?
      # A new record has no row to compare with, so its saver starts over.
      return if facts.change.create? && facts.row_exists
      facts.copy_with(own: RETRY, reason: Reason::None, app_handled_the_error: false, step: Step::CompareWithRow)
    end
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

  def broken_rule(facts : Facts) : String?
    return ANSWER if facts.ended? && facts.answered_true != facts.step.stored?
    return EXISTS unless (facts.row_file & ~facts.complete) == NONE
    return ONE_WINS if facts.overwrote_other_save
    # The draft of a save that did not end as stored is there for another try.
    return DRAFT if facts.change.uploads? && !facts.draft && (facts.step.refused? || facts.step.undone? || facts.before_commit?)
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
    cursor = 0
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
