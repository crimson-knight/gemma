module Gemma
  module Grant
    # What one save wrote for one attachment: the column value, the files it
    # promoted and their cached copies. Kept until the transaction settles.
    # :nodoc:
    class RecordedSave(T)
      getter written : T
      getter column_before : T
      getter list_of_promotions : Array({Gemma::FileAttachment, Gemma::StoredFile, Gemma::StoredFile, Bool})
      property? was_rolled_back = false

      def initialize(@written : T, @column_before : T, @list_of_promotions : Array({Gemma::FileAttachment, Gemma::StoredFile, Gemma::StoredFile, Bool}))
      end

      def list_of_promoted_files : Array(Gemma::StoredFile)
        list_of_promotions.map { |_attacher, _cached, promoted, _owned| promoted }
      end

      def list_of_temporary_files : Array(Gemma::StoredFile)
        list_of_promotions.compact_map { |_attacher, cached, _promoted, owned| cached if owned }
      end
    end

    # The attachment state of one record between commits, shared by
    # `has_one_attached_file` (`T` is `Gemma::StoredFile?`) and
    # `has_many_attached_files` (`T` is `Array(Gemma::StoredFile)`).
    #
    # Assigning only caches. Each save promotes the cached files it finds
    # and records a `RecordedSave`; Gemma registers a rollback callback for that entry with
    # the transaction, so a rollback (of the whole transaction, or of only
    # the savepoint that held the save) deletes exactly the files that save
    # promoted, once the row is certain not to name them. When the
    # transaction commits, the files the last save replaced or removed,
    # files earlier saves promoted and the last one replaced, and every
    # cached copy are deleted. Nothing is deleted before a commit.
    # :nodoc:
    abstract class TrackedAttachment(T)
      # The column value the committed row holds.
      getter committed : T
      @list_of_recorded_saves = [] of RecordedSave(T)
      @has_changed = false

      def initialize(@committed : T)
      end

      # Whether there are assignments no save has written yet.
      protected def mark_assignment : Nil
        @has_changed = true
      end

      def has_changed? : Bool
        @has_changed
      end

      # The column value Gemma expects the record to hold: what the last
      # save wrote, or what the committed row holds. A different value was
      # set on the column directly, bypassing the checks assignment makes.
      # Returns a fresh copy, so the record never holds Gemma's baseline.
      def expected_column : T
        if entry = @list_of_recorded_saves.reverse.find { |candidate| !candidate.was_rolled_back? }
          snapshot(entry.written)
        else
          snapshot(committed)
        end
      end

      def awaiting_commit? : Bool
        !@list_of_recorded_saves.empty?
      end

      def discard_drafts : Nil
        list_of_temporary_attachments.each(&.release_owned_draft)
      end

      abstract def current_value : T
      abstract def list_of_temporary_attachments : Array(Gemma::FileAttachment)

      # Promotes every cached file and records the save. Returns the entry,
      # whose restore_state_after_rollback the caller registers with the transaction.
      #
      # If one promotion fails, the files this call already promoted are
      # deleted and their attachers point back at the cached copies before
      # the error propagates, so a failed save leaves no stored file behind.
      def move_files_before_save(column_before : T) : RecordedSave(T)
        list_of_promotions = [] of {Gemma::FileAttachment, Gemma::StoredFile, Gemma::StoredFile, Bool}
        begin
          list_of_temporary_attachments.each do |file_attachment|
            cached = file_attachment.attached_file!
            owned = file_attachment.owns_draft?
            promoted = file_attachment.promote_for_record
            list_of_promotions << {file_attachment, cached, promoted, owned}
          end
        rescue error
          list_of_promotions.each do |file_attachment, cached, promoted, owned|
            if file_attachment.attached_file == promoted && list_of_files_in(current_value).includes?(promoted)
              file_attachment.restore_attached_file(cached, owned: owned)
            elsif owned
              delete_after_failure(cached)
            end
            delete_after_failure(promoted)
          end
          raise error
        end
        entry = RecordedSave(T).new(snapshot(current_value), snapshot(column_before), list_of_promotions)
        @list_of_recorded_saves << entry
        @has_changed = false
        entry
      end

      # Undoes one save: deletes the files it promoted, if allowed, and points their
      # attachers back at the cached copies, so a later save promotes them
      # again. Returns the column value the row holds once this save is
      # was_rolled_back: what the last save still standing wrote, or the committed
      # value. Grant may restore_state_after_rollback several saves in save order, so the value is
      # computed from what remains, not from what this save replaced. Safe
      # to call twice.
      #
      # The attachment keeps its assignments (a new file, or a removal) and
      # is marked changed, so the next save writes them again.
      #
      # The promoted files stay unless *can_delete_promoted_files* says that the
      # row is certain not to name them.
      # collar: none, internal rollback step; files_survive_stops_spec and spec/integration/servers run both outcomes through #save.
      def restore_state_after_rollback(entry : RecordedSave(T), can_delete_promoted_files : Bool = false) : T
        unless entry.was_rolled_back?
          entry.was_rolled_back = true
          @list_of_recorded_saves.delete(entry)
          entry.list_of_promotions.each do |file_attachment, cached, promoted, owned|
            if file_attachment.attached_file == promoted && list_of_files_in(current_value).includes?(promoted)
              file_attachment.restore_attached_file(cached, owned: owned)
            elsif owned
              delete_after_failure(cached)
            end
            if can_delete_promoted_files
              delete_after_failure(promoted)
            else
              Gemma::Log.warn { "kept #{promoted.storage_name}:#{promoted.storage_location}: nothing confirmed that its row was undone, so the row may name it" }
            end
          end
          @has_changed = true
        end
        expected_column
      end

      # After the transaction commits a save: deletes what the final row no
      # longer names, every file an earlier save promoted that the final
      # one replaced, and the cached copies.
      def delete_replaced_files_after_commit : Nil
        list_of_active_saves = @list_of_recorded_saves.reject(&.was_rolled_back?)
        @list_of_recorded_saves.clear
        return if list_of_active_saves.empty?

        final = list_of_active_saves.last.written
        previous = committed
        # The row already holds *final*; record that before any delete, so a
        # failed delete never leaves the record expecting the old column.
        @committed = final
        list_of_retained_files = list_of_files_in(final)
        list_of_replaced_files = list_of_files_in(previous) + list_of_active_saves.flat_map(&.list_of_promoted_files)
        list_of_replaced_files.uniq.each { |stored| delete_after_commit(stored) if ProtectAttachedFiles.can_delete?(::Grant::Transaction.in_explicit_transaction?, list_of_retained_files.includes?(stored)) }
        list_of_active_saves.flat_map(&.list_of_temporary_files).uniq!.each { |cached| delete_after_commit(cached) }
      end

      # After the record's destroy commits: deletes every stored file the
      # record held or any save in the transaction promoted, and the cached
      # copies those saves made.
      def delete_all_files_after_record_is_deleted : Nil
        list_of_active_saves = @list_of_recorded_saves.reject(&.was_rolled_back?)
        @list_of_recorded_saves.clear
        stored = list_of_files_in(committed) + list_of_active_saves.flat_map(&.list_of_promoted_files) + list_of_files_in(current_value).reject { |file| does_file_use_temporary_storage?(file) }
        stored.uniq.each { |file| delete_after_commit(file) }
        list_of_active_saves.flat_map(&.list_of_temporary_files).uniq!.each { |cached| delete_after_commit(cached) }
      end

      # Deletes *file* once the database has committed. A failure is logged
      # and the remaining deletes still run: the row is already final, so
      # the leftover file is orphaned storage, not a wrong record.
      private def delete_after_commit(file : Gemma::StoredFile) : Nil
        file.delete_from_storage
      rescue error : Gemma::Error | IO::Error | File::Error
        Gemma::Log.warn(exception: error) { "could not delete #{file.storage_name}:#{file.storage_location} after commit; it is orphaned" }
      end

      # Deletes *file* while undoing a failed save. A failure is logged so
      # the save's own error reaches the caller, and the remaining copies
      # are still deleted.
      private def delete_after_failure(file : Gemma::StoredFile) : Nil
        file.delete_from_storage
      rescue error : Gemma::Error | IO::Error | File::Error
        Gemma::Log.warn(exception: error) { "could not delete #{file.storage_name}:#{file.storage_location} after a failed save; it is orphaned" }
      end

      abstract def list_of_files_in(value : T) : Array(Gemma::StoredFile)

      # A copy of *value* that shares no mutable state with the record's
      # column, so changing the column in place never changes Gemma's
      # baseline (and so never passes the direct-write check).
      abstract def snapshot(value : T) : T
      abstract def does_file_use_temporary_storage?(file : Gemma::StoredFile) : Bool
    end

    # One `has_one_attached_file` attachment of one record.
    # :nodoc:
    class TrackedAttachedFile < TrackedAttachment(Gemma::StoredFile?)
      getter file_attachment : Gemma::FileAttachment

      def initialize(@file_attachment : Gemma::FileAttachment, committed : Gemma::StoredFile?)
        super(committed ? Gemma::StoredFile.from_json(committed.to_json) : nil)
        @file_attachment.restore_attached_file(committed)
      end

      def copy_for_record(fresh_identity : Bool) : self
        copy = self.class.new(file_attachment.new_attachment_with_same_storages, fresh_identity ? nil : expected_column)
        if file = attached_file
          if ProtectAttachedFiles.needs_copy?(fresh_identity, file_attachment.is_file_in_temporary_storage?)
            copy.file_attachment.attach_new_upload(file)
          else
            copy.file_attachment.restore_attached_file(snapshot(file))
          end
        else
          copy.file_attachment.restore_attached_file(nil)
        end
        copy.mark_assignment if fresh_identity || has_changed?
        copy
      end

      def discard_pending_edits : Nil
        discard_drafts
        file_attachment.restore_attached_file(expected_column)
        @has_changed = false
      end

      def matches_column?(value : Gemma::StoredFile?) : Bool
        value.to_json == expected_column.to_json
      end

      def attached_file : Gemma::StoredFile?
        file_attachment.attached_file
      end

      # Caches an upload: an `IO`, or a multipart part such as
      # `Amber::Router::File`.
      def attach_form_value(file_contents : IO) : Nil
        file_attachment.attach_new_upload(file_contents)
        @has_changed = true
      end

      # Attaches the cached file a client's reference names, after the
      # file_attachment has checked it.
      def attach_form_value(reference : Gemma::TemporaryFileReference) : Nil
        file_attachment.attach_form_value(reference)
        @has_changed = true
      end

      # Removes the attachment; the stored file is deleted after commit.
      def attach_form_value(value : Nil) : Nil
        file_attachment.replace_attached_file_with(nil)
        @has_changed = true
      end

      def attach_form_value(part : Input) : Nil forall Input
        return if Gemma::FileAttachment.empty_form_field?(part)
        file_attachment.attach_form_value(part)
        @has_changed = true
      end

      def current_value : Gemma::StoredFile?
        file_attachment.attached_file
      end

      def list_of_temporary_attachments : Array(Gemma::FileAttachment)
        file_attachment.is_file_in_temporary_storage? ? [file_attachment] : [] of Gemma::FileAttachment
      end

      def list_of_files_in(value : Gemma::StoredFile?) : Array(Gemma::StoredFile)
        value ? [value] : [] of Gemma::StoredFile
      end

      # A JSON round trip, so not even the metadata hashes are shared.
      def snapshot(value : Gemma::StoredFile?) : Gemma::StoredFile?
        value ? Gemma::StoredFile.from_json(value.to_json) : nil
      end

      def does_file_use_temporary_storage?(file : Gemma::StoredFile) : Bool
        file_attachment.is_file_in_temporary_storage?(file)
      end
    end

    # The `has_many_attached_files` list of one record.
    # :nodoc:
    class TrackedListOfAttachedFiles < TrackedAttachment(Array(Gemma::StoredFile))
      getter list_of_file_attachments : Array(Gemma::FileAttachment)

      def initialize(@build_file_attachment : Proc(Gemma::FileAttachment), committed : Array(Gemma::StoredFile)?)
        super(committed ? Array(Gemma::StoredFile).from_json(committed.to_json) : [] of Gemma::StoredFile)
        @list_of_file_attachments = snapshot(@committed).map do |stored|
          file_attachment = @build_file_attachment.call
          file_attachment.restore_attached_file(stored)
          file_attachment
        end
      end

      def copy_for_record(fresh_identity : Bool) : self
        copy = self.class.new(@build_file_attachment, fresh_identity ? nil : expected_column)
        copy.list_of_file_attachments.clear
        list_of_file_attachments.each do |attachment|
          duplicate = @build_file_attachment.call
          if ProtectAttachedFiles.needs_copy?(fresh_identity, attachment.is_file_in_temporary_storage?)
            duplicate.attach_new_upload(attachment.attached_file!)
          else
            duplicate.restore_attached_file(Gemma::StoredFile.from_json(attachment.attached_file!.to_json))
          end
          copy.list_of_file_attachments << duplicate
        end
        copy.mark_assignment if fresh_identity || has_changed?
        copy
      rescue error
        copy.try(&.discard_drafts)
        raise error
      end

      def discard_pending_edits : Nil
        discard_drafts
        # Reuse the objects held by rollback entries for their promoted files.
        list_of_promotions = @list_of_recorded_saves.flat_map(&.list_of_promotions)
        @list_of_file_attachments = expected_column.map do |file|
          promotion = list_of_promotions.find { |entry| entry[2] == file }
          attachment = promotion ? promotion[0] : @build_file_attachment.call
          attachment.restore_attached_file(file)
          attachment
        end
        @has_changed = false
      end

      def matches_column?(value : Array(Gemma::StoredFile)?) : Bool
        (value || [] of Gemma::StoredFile).to_json == expected_column.to_json
      end

      def list_of_files : Array(Gemma::StoredFile)
        list_of_file_attachments.compact_map(&.attached_file)
      end

      # Replaces the whole list. Every value is cached first; if one fails,
      # the list is unchanged and the files this call cached are deleted. A
      # value that names an existing cached file (a `TemporaryFileReference`,
      # a `StoredFile`, or their JSON) created nothing, so its file is retained.
      def replace_all_files_with(list_of_files_to_attach : Array(Input)) : Nil forall Input
        list_of_replacements = [] of Gemma::FileAttachment
        list_of_files_cached_here = [] of Gemma::StoredFile
        begin
          list_of_files_to_attach.each do |value|
            next if Gemma::FileAttachment.empty_form_field?(value)
            file_attachment = build(value)
            list_of_replacements << file_attachment
            cached_file = file_attachment.attached_file
            if cached_file && !names_an_existing_cached_file?(value)
              list_of_files_cached_here << cached_file
            end
          end
        rescue error
          list_of_files_cached_here.each { |cached_file| delete_after_failure(cached_file) }
          raise error
        end
        return if list_of_replacements.empty? && !list_of_files_to_attach.empty?
        list_of_file_attachments.each do |previous|
          next unless previous.owns_draft?
          previous.release_owned_draft unless list_of_replacements.any? { |replacement| replacement.attached_file == previous.attached_file }
        end
        @list_of_file_attachments = list_of_replacements
        @has_changed = true
      end

      def add_file(value : Input) : Nil forall Input
        return if Gemma::FileAttachment.empty_form_field?(value)
        list_of_file_attachments << build(value)
        @has_changed = true
      end

      # Removes *file* from the list; it is deleted after commit.
      def remove_file(file : Gemma::StoredFile) : Nil
        list_of_file_attachments.reject! do |attachment|
          next false unless attachment.attached_file == file
          attachment.release_owned_draft
          true
        end
        @has_changed = true
      end

      # Removes every file; they are deleted after commit.
      def remove_all_files : Nil
        discard_drafts
        list_of_file_attachments.clear
        @has_changed = true
      end

      def current_value : Array(Gemma::StoredFile)
        list_of_files
      end

      def list_of_temporary_attachments : Array(Gemma::FileAttachment)
        list_of_file_attachments.select(&.is_file_in_temporary_storage?)
      end

      def list_of_files_in(value : Array(Gemma::StoredFile)) : Array(Gemma::StoredFile)
        value
      end

      def snapshot(value : Array(Gemma::StoredFile)) : Array(Gemma::StoredFile)
        Array(Gemma::StoredFile).from_json(value.to_json)
      end

      def does_file_use_temporary_storage?(file : Gemma::StoredFile) : Bool
        list_of_file_attachments.any? { |file_attachment| file_attachment.attached_file == file && file_attachment.is_file_in_temporary_storage? }
      end

      # Whether *value* points at a file the cache already holds, rather than
      # bringing new bytes that `build` caches.
      private def names_an_existing_cached_file?(value) : Bool
        value.is_a?(Gemma::TemporaryFileReference) || value.is_a?(Gemma::StoredFile) || value.is_a?(String) || value.is_a?(Hash)
      end

      private def build(value) : Gemma::FileAttachment
        file_attachment = @build_file_attachment.call
        file_attachment.attach_form_value(value)
        file_attachment
      end
    end
  end
end
