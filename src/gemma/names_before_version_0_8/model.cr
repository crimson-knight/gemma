# Compatibility through the 0.x series. Remove in 1.0.0.
module Gemma
  module Grant
    @[Deprecated("Use `ModelWithAttachedFiles` instead")]
    alias Attachable = ModelWithAttachedFiles
    @[Deprecated("Use `ConvertAttachedFileForDatabaseColumn` instead")]
    alias AttachmentConverter = ConvertAttachedFileForDatabaseColumn
    @[Deprecated("Use `ConvertListOfAttachedFilesForDatabaseColumn` instead")]
    alias AttachmentListConverter = ConvertListOfAttachedFilesForDatabaseColumn
    @[Deprecated("Use `TrackedAttachment` instead")]
    alias AttachmentState = TrackedAttachment
    @[Deprecated("Use `TrackedAttachedFile` instead")]
    alias SingleAttachment = TrackedAttachedFile
    @[Deprecated("Use `TrackedListOfAttachedFiles` instead")]
    alias AttachmentList = TrackedListOfAttachedFiles
    @[Deprecated("Use `RecordedSave` instead")]
    alias SaveEntry = RecordedSave

    module ModelWithAttachedFiles
      @[Deprecated("Use `has_one_attached_file with uploaded_with:` instead")]
      macro has_one_attached(name, uploader = Gemma::Uploader)
        has_one_attached_file {{ name }}, uploaded_with: {{ uploader }}
      end

      @[Deprecated("Use `has_many_attached_files with uploaded_with: and name_of_one_file:` instead")]
      macro has_many_attached(name, uploader = Gemma::Uploader, singular = nil)
        has_many_attached_files {{ name }}, uploaded_with: {{ uploader }}, name_of_one_file: {{ singular }}
      end

      # :nodoc:
      macro support_previous_single_file_names(attachment_name)
        @[Deprecated("Use `url_of_{{ attachment_name.id }}` instead")]
        def {{ attachment_name.id }}_url(**options) : String?
          url_of_{{ attachment_name.id }}(**options)
        end

        @[Deprecated("Use `has_{{ attachment_name.id }}_changed?` instead")]
        def {{ attachment_name.id }}_changed? : Bool
          has_{{ attachment_name.id }}_changed?
        end
      end

      # :nodoc:
      macro support_previous_list_names(attachment_name, collection_name, plural, singular, previous_singular)
        {% if attachment_name.id != collection_name.id %}
          @[Deprecated("Use `{{ collection_name.id }}` instead")]
          def {{ attachment_name.id }} : Array(Gemma::StoredFile)
            {{ collection_name.id }}
          end

          @[Deprecated("Use `{{ collection_name.id }}=` instead")]
          def {{ attachment_name.id }}=(values : Array(Input)) : Nil forall Input
            self.{{ collection_name.id }} = values
          end
        {% end %}

        @[Deprecated("Use `remove_all_{{ plural.id }}` instead")]
        def clear_{{ attachment_name.id }} : Nil
          remove_all_{{ plural.id }}
        end

        @[Deprecated("Use `have_{{ plural.id }}_changed?` instead")]
        def {{ attachment_name.id }}_changed? : Bool
          have_{{ plural.id }}_changed?
        end

        {% if previous_singular.id == singular.id %}
          @[Deprecated("Use `add_{{ singular.id }}(file:)` instead")]
          def add_{{ singular.id }}(*, value : Input) : Nil forall Input
            add_{{ singular.id }}(value)
          end
        {% else %}
          @[Deprecated("Use `add_{{ singular.id }}(file:)` instead")]
          def add_{{ previous_singular.id }}(value : Input) : Nil forall Input
            add_{{ singular.id }}(value)
          end

          @[Deprecated("Use `remove_{{ singular.id }}` instead")]
          def remove_{{ previous_singular.id }}(file : Gemma::StoredFile) : Nil
            remove_{{ singular.id }}(file)
          end
        {% end %}
      end
    end

    abstract class TrackedAttachment(T)
      @[Deprecated("Use `delete_replaced_files_after_commit` instead")]
      def commit_save : Nil
        # The files wait for the commit when the caller's transaction is still open.
        ::Grant::Transaction.after_all_transactions_commit { delete_replaced_files_after_commit }
      end

      @[Deprecated("Use `delete_all_files_after_record_is_deleted` instead")]
      def commit_destroy : Nil
        # The files wait for the commit when the caller's transaction is still open.
        ::Grant::Transaction.after_all_transactions_commit { delete_all_files_after_record_is_deleted }
      end

      @[Deprecated("Use `has_changed?` instead")]
      def changed? : Bool
        has_changed?
      end

      @[Deprecated("Use `move_files_before_save` instead")]
      def prepare_save(column_before : T) : RecordedSave(T)
        move_files_before_save(column_before)
      end

      @[Deprecated("Use `restore_state_after_rollback` instead")]
      def undo(entry : RecordedSave(T)) : T
        restore_state_after_rollback(entry)
      end
    end
  end
end
