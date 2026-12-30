require "../file_attachment"
require "./convert_attached_file_for_database_column"
require "./protect_attached_files"
require "./tracked_attachment"

module Gemma
  module Grant
    # :nodoc:
    annotation TrackAttachedColumn
    end

    # Attachments on Grant models.
    #
    # ```
    # class User < Grant::Base
    #   include Gemma::Grant::ModelWithAttachedFiles
    #
    #   column id : Int64, primary: true
    #
    #   has_one_attached_file :avatar, uploaded_with: AvatarUploader # declares avatar_data
    #   has_many_attached_files :documents                           # declares documents_data
    # end
    # ```
    #
    # Each macro declares its `<attachment_name>_data` column (TEXT, holding the file's
    # JSON), so the table needs that column and the model must not declare
    # it again. Assigning caches the upload; `save` promotes it to the store
    # inside the save transaction and writes the column in the same statement. Replaced,
    # removed and cached files are deleted only after the save commits, and a
    # promoted file is deleted again if the save is certain to be undone (the
    # whole transaction, or only the savepoint that held it). When a COMMIT
    # fails, the row may be stored, so both files stay. Setting the column
    # directly is refused at save: it would skip the checks assignment makes.
    module ModelWithAttachedFiles
      macro included
        around_save :save_with_attached_files
        around_destroy :destroy_with_attached_files

        # Gemma guards direct and in-place edits itself. Let Grant update
        # changed columns only, preserving the application's own watches.
        def self.mutation_detected_attributes : Array(String)
          watched = super
          \{% for field in @type.instance_vars %}
            \{% if (attachment = field.annotation(::Gemma::Grant::TrackAttachedColumn)) && attachment[:many] %}
              watched |= [\{{ attachment[:column] }}]
            \{% end %}
          \{% end %}
          watched
        end

        # Remembers a block that raised: its files can go when it is undone.
        # On MySQL each transaction starts with one SAVEPOINT more.
        def self.transaction(options : ::Grant::Transaction::Options, & : -> T) : T? forall T
          enclosing = ::Grant::Transaction.current_state_for?(transaction_adapter)
          super(options) do
            # COMMIT can fail on the way out of a return, after Grant has
            # removed this state and exposed a different database's transaction.
            current = ::Grant::Transaction.current_state_for?(transaction_adapter)
            ::Gemma::Grant::ProtectAttachedFiles.mark_beginning(current, enclosing)
            begin
              yield
            rescue error
              ::Gemma::Grant::ProtectAttachedFiles.note_raising_block(current, enclosing)
              raise error
            end
          end
        end
      end

      # :nodoc:
      def __reset_for_copy(fresh_identity : Bool) : Nil
        {% for field in @type.instance_vars %}
          {% if attachment = field.annotation(::Gemma::Grant::TrackAttachedColumn) %}
            {% column = attachment[:column].id %}
            @{{ field.name }} = {{ field.name }}.copy_for_record(fresh_identity)
            @{{ column }} = fresh_identity ? nil : {{ field.name }}.expected_column
          {% end %}
        {% end %}
        super
      end

      # Whether the latest save undid what it wrote, or stopped before it wrote.
      @[JSON::Field(ignore: true)]
      @[YAML::Field(ignore: true)]
      @_gemma_save_was_undone : Bool = false

      # Saves the record as Grant does. Also answers `false`, with an error on
      # `:base`, when a callback of the app handles the error that stopped the save:
      # its row and files are undone by then.
      # collar: none, undone_save_spec runs both answers of #save on every database.
      def save(*, validate : Bool = true, skip_timestamps : Bool = false, context : (Symbol | Array(Symbol))? = nil) : Bool
        @_gemma_save_was_undone = false
        answer_of_grant = super(validate: validate, skip_timestamps: skip_timestamps, context: context)
        answer = ProtectAttachedFiles.answer_of_save(answer_of_grant, @_gemma_save_was_undone)
        errors << ::Grant::Error.new(:base, ProtectAttachedFiles::UNDONE) if answer != answer_of_grant
        answer
      end

      # Rebuilds the attachment baselines only after Grant finds the row.
      # collar: none, commit_without_an_answer_spec checks reload across two databases.
      def reload : self
        # A second handle can reload an intermediate save before writing its
        # own version. Restore its pre-reload columns along with Grant's saves.
        transaction = ::Grant::Transaction.current_state_for?(self.class.transaction_adapter)
        restore_record = __transaction_rollback_action if transaction
        super
        if transaction && restore_record
          undo_reload = Proc(Nil).new do
            restore_record.call
            {% for field in @type.instance_vars %}
              {% if attachment = field.annotation(::Gemma::Grant::TrackAttachedColumn) %}
                if current = @{{ field.name }}
                  unless current.matches_column?({{ attachment[:column].id }})
                    current.discard_drafts
                    @{{ field.name }} = nil
                  end
                end
              {% end %}
            {% end %}
          end
          # Grant's enlist helper targets the top of the fiber stack. Unlike
          # save, reload can run with another database on top.
          transaction.list_of_record_rollback_actions << undo_reload
          ProtectAttachedFiles.keep_undo_until_commit(transaction, undo_reload, Proc(Nil).new { })
        end
        {% for field in @type.instance_vars %}
          {% if field.annotation(::Gemma::Grant::TrackAttachedColumn) %}
            {% attachment = field.annotation(::Gemma::Grant::TrackAttachedColumn) %}
            {% column = attachment[:column].id %}
            previous_tracker = @{{ field.name }}
            unless previous_tracker && previous_tracker.awaiting_commit? && previous_tracker.matches_column?({{ column }})
              previous_tracker.try(&.discard_drafts)
              @{{ field.name }} = nil
              {{ field.name }}
            else
              previous_tracker.discard_pending_edits
            end
          {% end %}
        {% end %}
        self
      end

      private def current_attachment_row : self?
        return if new_record?
        self.class.uncached do
          self.class.where({self.class.primary_name => primary_key_value}).lock.first
        end
      end

      # collar: none, private around_save step; files_survive_stops_spec and spec/integration/servers run it through #save.
      private def save_with_attached_files(block : Proc(Nil)) : Nil
        @_gemma_save_was_undone = true
        writes_every_column = !(self.class.partial_updates? && self.class.__partial_update_safe?)
        needs_check = writes_every_column
        {% for field in @type.instance_vars %}
          {% if field.annotation(::Gemma::Grant::TrackAttachedColumn) %}
            needs_check ||= {{ field.name }}.has_changed?
          {% end %}
        {% end %}
        row = current_attachment_row if needs_check
        writes_every_column = false unless row
        conflict = false
        {% for field in @type.instance_vars %}
          {% if attachment = field.annotation(::Gemma::Grant::TrackAttachedColumn) %}
            {% column = attachment[:column].id %}
            if ProtectAttachedFiles.must_compare?({{ field.name }}.has_changed?, writes_every_column)
              matches = row && {{ field.name }}.matches_column?(row.{{ column }})
              unless ProtectAttachedFiles.can_promote?(new_record?, !!matches)
                errors << ::Grant::Error.new(:{{ attachment[:field_name].id }}, ProtectAttachedFiles::CONFLICT)
                conflict = true
              end
            end
          {% end %}
        {% end %}
        abort!(nil) if conflict
        write_row_and_files(block)
      end

      # Copies the drafts, writes the row, and registers what undoes both.
      # collar: none, private around_save step; files_survive_stops_spec and spec/integration/servers run it through #save.
      private def write_row_and_files(block : Proc(Nil)) : Nil
        list_of_undo_actions = [] of Proc(Bool, Nil)
        restore_record = __transaction_rollback_action
        row_may_be_written = false
        save_was_undone = true
        finished = false
        database_ended_transaction = false
        transaction = ::Grant::Transaction.current_state_for?(self.class.transaction_adapter) || raise Gemma::Error.new("Expected the save to run in a transaction")
        undo = Proc(Nil).new do
          ending = ProtectAttachedFiles.ending_of(row_may_be_written, transaction.open?, transaction.gemma_block_raised?, transaction.gemma_was_open_until_then?, database_ended_transaction)
          can_delete = ProtectAttachedFiles.can_delete_promoted?(ending)
          list_of_undo_actions.reverse_each(&.call(can_delete))
        end
        begin
          {% for field in @type.instance_vars %}
            {% if attachment = field.annotation(::Gemma::Grant::TrackAttachedColumn) %}
              _prepare_{{ field.name }}(list_of_undo_actions)
            {% end %}
          {% end %}
          if list_of_undo_actions.empty?
            # No savepoint: what Grant writes stands, also if the app handles an error.
            save_was_undone = false
            ProtectAttachedFiles.keep_undo_until_commit(transaction, restore_record, undo)
            block.call
          else
            # A savepoint of its own: when the database confirms that it undid the
            # row, the files can go, also if the app handles the error and commits.
            self.class.transaction(requires_new: true) do
              # An undone record is as new and as edited as before this save.
              ::Grant::Transaction.enlist_record_rollback_action(restore_record)
              ProtectAttachedFiles.keep_undo_until_commit(transaction, restore_record, undo)
              row_may_be_written = true
              block.call
              raise ::Grant::Transaction::Rollback.new if around_halted?
              finished = true
            end
            save_was_undone = !finished
          end
        rescue error
          if row_may_be_written
            database_ended_transaction = transaction.adapter.transaction_aborted?(transaction.raw_connection)
          else
            undo.call
          end
          raise error
        ensure
          # Last, because a callback may have saved this record once more.
          @_gemma_save_was_undone = save_was_undone
        end
      end

      # Locks the current row and performs the deletion in the same transaction.
      def destroy : Bool
        self.class.transaction { super } || false
      end

      # Grant's direct delete skips model callbacks, including around_destroy.
      def delete : self
        self.class.transaction do
          row = current_attachment_row
          restore_record = __transaction_rollback_action
          super
          settle_deleted_files(row, restore_record)
        end
        self
      end

      private def destroy_with_attached_files(block : Proc(Nil)) : Nil
        row = current_attachment_row
        restore_record = __transaction_rollback_action
        block.call
        settle_deleted_files(row, restore_record)
      end

      # collar: none, commit_without_an_answer_spec rolls back both delete paths.
      private def settle_deleted_files(row : self?, restore_record : Proc(Nil)) : Nil
        return unless destroyed?
        transaction = ::Grant::Transaction.current_state_for?(self.class.transaction_adapter) || raise Gemma::Error.new("Expected the deletion to run in a transaction")
        ProtectAttachedFiles.keep_undo_until_commit(transaction, restore_record, Proc(Nil).new { })
        ::Grant::Transaction.after_all_transactions_commit do
          {% for field in @type.instance_vars %}
            {% if field.annotation(::Gemma::Grant::TrackAttachedColumn) %}
              row.{{ field.name }}.delete_all_files_after_record_is_deleted if row
              {{ field.name }}.discard_drafts
            {% end %}
          {% end %}
        end
      end

      macro has_one_attached_file(attachment_name, uploaded_with = Gemma::Uploader, temporary_storage_name = "temporary", permanent_storage_name = "permanent")
        {% state = "_#{attachment_name.id}_attachment".id %}
        {% column = "#{attachment_name.id}_data".id %}

        column {{ column }} : Gemma::StoredFile?, converter: Gemma::Grant::ConvertAttachedFileForDatabaseColumn, column_type: "TEXT"

        @[JSON::Field(ignore: true)]
        @[YAML::Field(ignore: true)]
        @[::Gemma::Grant::TrackAttachedColumn(column: {{ column.stringify }}, field_name: {{ attachment_name.id.stringify }}, many: false)]
        @{{ state }} : Gemma::Grant::TrackedAttachedFile?

        # A loaded record trusts its row; a new record starts empty, so a
        # value set on the column directly is refused at save.
        protected def {{ state }} : Gemma::Grant::TrackedAttachedFile
          @{{ state }} ||= Gemma::Grant::TrackedAttachedFile.new({{ uploaded_with }}::FileAttachment.new(temporary_storage_name: {{ temporary_storage_name }}, permanent_storage_name: {{ permanent_storage_name }}), new_record? ? nil : {{ column }})
        end

        # Caches *value* as the new {{ attachment_name.id }}: an `IO`, a multipart part
        # (`Amber::Router::File`), a `Gemma::TemporaryFileReference` from a
        # re-rendered form, or nil to remove it. Stored on `save`.
        def {{ attachment_name.id }}=(value : Input) : Nil forall Input
          {{ state }}.attach_form_value(value)
        end

        # Returns the current attachment, or nil when the field is empty.
        def {{ attachment_name.id }} : Gemma::StoredFile?
          {{ state }}.attached_file
        end

        # Clears the attachment and schedules the saved file for deletion after commit.
        def remove_{{ attachment_name.id }} : Nil
          self.{{ attachment_name.id }} = nil
        end

        # Returns the current file’s storage address, or nil for an empty field.
        def url_of_{{ attachment_name.id }}(**options) : String?
          {{ attachment_name.id }}.try &.url(**options)
        end

        # Returns whether the attachment has unsaved changes.
        def has_{{ attachment_name.id }}_changed? : Bool
          {{ state }}.has_changed?
        end

        # :nodoc:
        def _gemma_files_for_{{ attachment_name.id }} : Gemma::StoredFile?
          {{ attachment_name.id }}
        end

        support_previous_single_file_names({{ attachment_name }})

        after_find { {{ state }} }
        private def _prepare_{{ state }}(list_of_undo_actions : Array(Proc(Bool, Nil))) : Nil
          attachment = {{ state }}
          unless {{ column }}.to_json == attachment.expected_column.to_json
            abort!("{{ column }} was set directly; assign {{ attachment_name.id }} a file or a Gemma::TemporaryFileReference instead")
          end
          return unless attachment.has_changed?

          entry = attachment.move_files_before_save({{ column }})
          self.{{ column }} = attachment.snapshot(entry.written)
          list_of_undo_actions << Proc(Bool, Nil).new do |can_delete_promoted_files|
            restored = attachment.restore_state_after_rollback(entry, can_delete_promoted_files)
            if attachment.same?(@{{ state }})
              @{{ column }} = restored
            else
              # A reload displaced this tracker. Its restored drafts are unreachable.
              attachment.discard_drafts
            end
          end
          ::Grant::Transaction.after_all_transactions_commit do
            attachment.delete_replaced_files_after_commit unless entry.was_rolled_back?
          end
        end
      end

      # Keeps the declared column and validation field. Only an unprefixed
      # collection gains `list_of_`. Helpers use the words after the prefix,
      # dropping a final "s" for one file unless *name_of_one_file* is given.
      macro has_many_attached_files(attachment_name, uploaded_with = Gemma::Uploader, name_of_one_file = nil, temporary_storage_name = "temporary", permanent_storage_name = "permanent")
        {% state = "_#{attachment_name.id}_attachments".id %}
        {% column = "#{attachment_name.id}_data".id %}
        {% suffix = attachment_name.id.stringify.gsub(/^(list|collection|array)_of_/, "") %}
        {% plural = suffix == "" ? attachment_name.id : suffix.id %}
        {% collection_name = plural == attachment_name.id ? "list_of_#{plural}".id : attachment_name.id %}
        {% singular = plural.stringify.gsub(/s$/, "") %}
        {% previous_singular = (name_of_one_file || attachment_name.id.stringify.gsub(/s$/, "")).id %}
        {% name_of_one_file = (name_of_one_file || (singular == "" ? plural : singular)).id %}

        column {{ column }} : Array(Gemma::StoredFile)?, converter: Gemma::Grant::ConvertListOfAttachedFilesForDatabaseColumn, column_type: "TEXT"

        @[JSON::Field(ignore: true)]
        @[YAML::Field(ignore: true)]
        @[::Gemma::Grant::TrackAttachedColumn(column: {{ column.stringify }}, field_name: {{ attachment_name.id.stringify }}, many: true)]
        @{{ state }} : Gemma::Grant::TrackedListOfAttachedFiles?

        protected def {{ state }} : Gemma::Grant::TrackedListOfAttachedFiles
          @{{ state }} ||= Gemma::Grant::TrackedListOfAttachedFiles.new(Proc(Gemma::FileAttachment).new { {{ uploaded_with }}::FileAttachment.new(temporary_storage_name: {{ temporary_storage_name }}, permanent_storage_name: {{ permanent_storage_name }}) }, new_record? ? nil : {{ column }})
        end

        # Replaces every {{ attachment_name.id }} with *list_of_files* (uploads or cached
        # references). The old files are deleted after the save commits.
        def {{ collection_name }}=(list_of_files : Array(Input)) : Nil forall Input
          {{ state }}.replace_all_files_with(list_of_files)
        end

        # Returns the current files in attachment order.
        def {{ collection_name }} : Array(Gemma::StoredFile)
          {{ state }}.list_of_files
        end

        # Caches *file* and adds it to the list. Stored on `save`.
        def add_{{ name_of_one_file }}(file : Input) : Nil forall Input
          {{ state }}.add_file(file)
        end

        # Takes *file* out of the list. It is deleted after the save commits;
        # without a save, nothing is deleted.
        def remove_{{ name_of_one_file }}(file : Gemma::StoredFile) : Nil
          {{ state }}.remove_file(file)
        end

        # Empties the list. The files are deleted after the save commits.
        def remove_all_{{ plural }} : Nil
          {{ state }}.remove_all_files
        end

        # Returns whether the file list has unsaved changes.
        def have_{{ plural }}_changed? : Bool
          {{ state }}.has_changed?
        end

        # :nodoc:
        def _gemma_files_for_{{ attachment_name.id }} : Array(Gemma::StoredFile)
          {{ collection_name }}
        end

        support_previous_list_names({{ attachment_name }}, {{ collection_name }}, {{ plural }}, {{ name_of_one_file }}, {{ previous_singular.stringify }})

        after_find { {{ state }} }
        private def _prepare_{{ state }}(list_of_undo_actions : Array(Proc(Bool, Nil))) : Nil
          attachment = {{ state }}
          unless ({{ column }} || [] of Gemma::StoredFile).to_json == attachment.expected_column.to_json
            abort!("{{ column }} was set directly; use {{ collection_name }}=, add_{{ name_of_one_file }} or remove_{{ name_of_one_file }} instead")
          end
          return unless attachment.has_changed?

          entry = attachment.move_files_before_save({{ column }} || [] of Gemma::StoredFile)
          self.{{ column }} = attachment.snapshot(entry.written)
          list_of_undo_actions << Proc(Bool, Nil).new do |can_delete_promoted_files|
            restored = attachment.restore_state_after_rollback(entry, can_delete_promoted_files)
            if attachment.same?(@{{ state }})
              @{{ column }} = restored
            else
              # A reload displaced this tracker. Its restored drafts are unreachable.
              attachment.discard_drafts
            end
          end
          ::Grant::Transaction.after_all_transactions_commit do
            attachment.delete_replaced_files_after_commit unless entry.was_rolled_back?
          end
        end
      end
    end
  end
end
