module Gemma::Grant
  # :nodoc:
  module ProtectAttachedFiles
    KEEP     = "A file goes only after the last record that needs it is gone and that change is final."
    PRESENT  = "Every file a saved record names exists."
    OWNED    = "When everything has ended, every permanent file belongs to a record."
    CONFLICT = "was changed by someone else; reload and try again"
    UNDONE   = "The record was not saved because an error stopped the save"

    # Marks the beginning of a transaction on MySQL.
    BEGINNING = "gemma_beginning"

    def self.needs_copy?(fresh_identity : Bool, temporary : Bool) : Bool
      fresh_identity || temporary
    end

    def self.can_promote?(new_record : Bool, matches_row : Bool) : Bool
      new_record || matches_row
    end

    # A save that writes every column also writes the attachments it left alone,
    # so those have to match the row as well.
    # collar: none, save_stops_anywhere_spec walks this decision through every save of a record.
    def self.must_compare?(edited : Bool, writes_every_column : Bool) : Bool
      edited || writes_every_column
    end

    # What is known about a save that is being undone.
    enum Ending
      # COMMIT may have been sent, and its result is not known here.
      Unknown
      # The save stopped before it wrote its row.
      RowWasNotWritten
      # The database confirmed the return to the savepoint before the row.
      SavepointWasUndone
      # The transaction's block raised, so its COMMIT is never sent, and nothing
      # committed the transaction before that.
      BlockRaised
      # The database itself ended the transaction, so no COMMIT can store it.
      DatabaseEndedTransaction
    end

    # Reads the ending from the facts at hand. Without one of them it is unknown.
    # collar: none, save_stops_anywhere_spec walks this decision through every end of a save.
    def self.ending_of(row_may_be_written : Bool, transaction_is_open : Bool, block_raised : Bool, was_open_until_then : Bool, database_ended_transaction : Bool) : Ending
      return Ending::RowWasNotWritten unless row_may_be_written
      return Ending::SavepointWasUndone if transaction_is_open
      return Ending::BlockRaised if block_raised && was_open_until_then
      return Ending::DatabaseEndedTransaction if database_ended_transaction
      Ending::Unknown
    end

    # The new files go only when the row is certain not to name them. A file too
    # many can be found later; a lost one cannot be brought back.
    # collar: none, save_stops_anywhere_spec walks this decision through every end of a save.
    def self.can_delete_promoted?(ending : Ending) : Bool
      case ending
      in .row_was_not_written?, .savepoint_was_undone?, .block_raised?, .database_ended_transaction? then true
      in .unknown?                                                                                   then false
      end
    end

    # Grant answers true when the app handles the error that stopped a save. The
    # answer is true only when what the save wrote stands.
    # collar: none, save_stops_anywhere_spec walks this decision through every end of a save.
    def self.answer_of_save(answer_of_grant : Bool, save_was_undone : Bool) : Bool
      answer_of_grant && !save_was_undone
    end

    # Only a new, still-open transaction belongs to this invocation.
    # collar: none, save_stops_anywhere_spec walks joined, independent and closed states.
    def self.can_mark_block?(same_as_enclosing : Bool, is_open : Bool) : Bool
      !same_as_enclosing && is_open
    end

    # MySQL commits the open transaction at a schema change, and its savepoints go
    # with it. A savepoint set right after BEGIN shows later whether that happened.
    # collar: none, internal step of the model's .transaction; undone_save_spec covers it through a schema change on MySQL.
    def self.mark_beginning(transaction : ::Grant::Transaction::TransactionState?, enclosing : ::Grant::Transaction::TransactionState?) : Nil
      return unless transaction && can_mark_block?(transaction.same?(enclosing), transaction.open?)
      return if transaction.begin_pending? || !transaction.adapter.mysql?
      transaction.adapter.open(&.unprepared.exec("SAVEPOINT #{BEGINNING}"))
    end

    # Whether the transaction is still the one that began. When the database
    # refuses or does not answer, nobody can tell, so the answer is false.
    # collar: none, private step of .note_raising_block; undone_save_spec covers both answers on MySQL.
    private def self.still_open?(transaction : ::Grant::Transaction::TransactionState) : Bool
      return true if transaction.begin_pending? || !transaction.adapter.mysql?
      transaction.adapter.open(&.unprepared.exec("RELEASE SAVEPOINT #{BEGINNING}"))
      true
    rescue error : ::Grant::ErrorBase | DB::Error | IO::Error
      Gemma::Log.debug(exception: error) { "the transaction is not the one that began" }
      false
    end

    # Notes that the block of the transaction opened inside *enclosing* raised.
    # An error of COMMIT itself can pass here too, when the block was left with
    # `return` or `break`; the transaction is closed by then.
    # collar: none, internal step of the model's .transaction; files_survive_stops_spec covers both sides through it.
    def self.note_raising_block(transaction : ::Grant::Transaction::TransactionState?, enclosing : ::Grant::Transaction::TransactionState?) : Nil
      return unless transaction && can_mark_block?(transaction.same?(enclosing), transaction.open?)
      transaction.gemma_block_raised = true
      transaction.gemma_was_open_until_then = still_open?(transaction)
    end

    def self.can_delete?(enclosing_transaction : Bool, retained : Bool) : Bool
      !enclosing_transaction && !retained
    end

    # A nonjoinable savepoint consumes both halves of a callback pair.
    # Re-enlist the undo on its parent, once per release on this connection.
    # collar: none, transaction_boundaries_spec and commit_without_an_answer_spec cover releases and rollback.
    def self.keep_undo_until_commit(transaction : ::Grant::Transaction::TransactionState, restore_record : Proc(Nil), undo : Proc(Nil)) : Nil
      released = Proc(Nil).new do
        if transaction.open?
          transaction.list_of_record_rollback_actions << restore_record
          keep_undo_until_commit(transaction, restore_record, undo)
        end
      end
      transaction.pending_callbacks << {on_commit: released, on_rollback: undo}
    end
  end
end

class Grant::Transaction::TransactionState
  # Whether the block of this transaction raised, so that no COMMIT follows.
  # :nodoc:
  property? gemma_block_raised : Bool = false

  # Whether the transaction was still the one that began when its block raised.
  # :nodoc:
  property? gemma_was_open_until_then : Bool = false
end
