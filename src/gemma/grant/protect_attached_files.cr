module Gemma::Grant
  # :nodoc:
  module ProtectAttachedFiles
    KEEP     = "A file goes only after the last record that needs it is gone and that change is final."
    PRESENT  = "Every file a saved record names exists."
    OWNED    = "When everything has ended, every permanent file belongs to a record."
    CONFLICT = "was changed by someone else; reload and try again"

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
      # The transaction's block raised, so its COMMIT is never sent.
      BlockRaised
      # The database itself ended the transaction, so no COMMIT can store it.
      DatabaseEndedTransaction
    end

    # Reads the ending from the facts at hand. Without one of them it is unknown.
    # collar: none, save_stops_anywhere_spec walks this decision through every end of a save.
    def self.ending_of(row_may_be_written : Bool, transaction_is_open : Bool, block_raised : Bool, database_ended_transaction : Bool) : Ending
      return Ending::RowWasNotWritten unless row_may_be_written
      return Ending::SavepointWasUndone if transaction_is_open
      return Ending::BlockRaised if block_raised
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

    # Notes that the block of the transaction opened inside *enclosing* raised.
    # An error of COMMIT itself can pass here too, when the block was left with
    # `return` or `break`; the transaction is closed by then.
    # collar: none, internal step of the model's .transaction; files_survive_stops_spec covers both sides through it.
    def self.note_raising_block(enclosing : ::Grant::Transaction::TransactionState?) : Nil
      return unless transaction = ::Grant::Transaction.current_state?
      return if transaction.same?(enclosing) || !transaction.open?
      transaction.gemma_block_raised = true
    end

    def self.can_delete?(enclosing_transaction : Bool, retained : Bool) : Bool
      !enclosing_transaction && !retained
    end

    # A nonjoinable savepoint consumes both halves of a callback pair.
    # Re-enlist the undo on its parent, once per release on this connection.
    def self.keep_undo_until_commit(restore_record : Proc(Nil), undo : Proc(Nil)) : Nil
      return unless transaction = ::Grant::Transaction.current_state?
      released = Proc(Nil).new do
        if transaction.same?(::Grant::Transaction.current_state?)
          ::Grant::Transaction.enlist_record_rollback_action(restore_record)
          keep_undo_until_commit(restore_record, undo)
        end
      end
      ::Grant::Transaction.enqueue_pending_callback(released, undo)
    end
  end
end

class Grant::Transaction::TransactionState
  # Whether the block of this transaction raised, so that no COMMIT follows.
  # :nodoc:
  property? gemma_block_raised : Bool = false
end
