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
