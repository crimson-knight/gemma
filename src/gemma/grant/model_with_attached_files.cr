require "../file_attachment"
require "./convert_attached_file_for_database_column"
require "./tracked_attachment"

module Gemma
  module Grant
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
    # in `before_save` and writes the column in the same statement. Replaced,
    # removed and cached files are deleted only after the save commits, and a
    # promoted file is deleted again if the save rolls back (the whole
    # transaction, or only the savepoint that held it). Setting the column
    # directly is refused at save: it would skip the checks assignment makes.
    module ModelWithAttachedFiles
      macro has_one_attached_file(attachment_name, uploaded_with = Gemma::Uploader)
        {% state = "_#{attachment_name.id}_attachment".id %}
        {% column = "#{attachment_name.id}_data".id %}

        column {{ column }} : Gemma::StoredFile?, converter: Gemma::Grant::ConvertAttachedFileForDatabaseColumn, column_type: "TEXT"

        @[JSON::Field(ignore: true)]
        @[YAML::Field(ignore: true)]
        @{{ state }} : Gemma::Grant::TrackedAttachedFile?

        # A loaded record trusts its row; a new record starts empty, so a
        # value set on the column directly is refused at save.
        private def {{ state }} : Gemma::Grant::TrackedAttachedFile
          @{{ state }} ||= Gemma::Grant::TrackedAttachedFile.new({{ uploaded_with }}::FileAttachment.new, new_record? ? nil : {{ column }})
        end

        # Caches *value* as the new {{ attachment_name.id }}: an `IO`, a multipart part
        # (`Amber::Router::File`), a `Gemma::TemporaryFileReference` from a
        # re-rendered form, or nil to remove it. Stored on `save`.
        def {{ attachment_name.id }}=(value) : Nil
          {{ state }}.attach_form_value(value)
        end

        def {{ attachment_name.id }} : Gemma::StoredFile?
          {{ state }}.attached_file
        end

        def remove_{{ attachment_name.id }} : Nil
          self.{{ attachment_name.id }} = nil
        end

        def url_of_{{ attachment_name.id }}(**options) : String?
          {{ attachment_name.id }}.try &.url(**options)
        end

        def has_{{ attachment_name.id }}_changed? : Bool
          {{ state }}.has_changed?
        end

        # :nodoc:
        def _gemma_files_for_{{ attachment_name.id }}
          {{ attachment_name.id }}
        end

        support_previous_single_file_names({{ attachment_name }})

        after_find { {{ state }} }
        before_save :_prepare_{{ attachment_name.id }}_attachment
        after_save_commit :_commit_{{ attachment_name.id }}_attachment
        after_destroy_commit :_destroy_{{ attachment_name.id }}_attachment

        private def _prepare_{{ attachment_name.id }}_attachment : Nil
          attachment = {{ state }}
          unless {{ column }}.to_json == attachment.expected_column.to_json
            abort!("{{ column }} was set directly; assign {{ attachment_name.id }} a file or a Gemma::TemporaryFileReference instead")
          end
          return unless attachment.has_changed?

          entry = attachment.move_files_before_save({{ column }})
          self.{{ column }} = attachment.snapshot(entry.written)
          # Registered with the transaction, so a rollback of the save, of
          # the savepoint holding it, or of the whole transaction undoes
          # exactly this save.
          ::Grant::Transaction.enqueue_pending_callback(
            Proc(Nil).new { },
            Proc(Nil).new { self.{{ column }} = attachment.restore_state_after_rollback(entry) }
          )
        end

        private def _commit_{{ attachment_name.id }}_attachment : Nil
          {{ state }}.delete_replaced_files_after_commit
        end

        private def _destroy_{{ attachment_name.id }}_attachment : Nil
          {{ state }}.delete_all_files_after_record_is_deleted
        end
      end

      # *name_of_one_file* names the single-file helpers (`add_<name_of_one_file>`,
      # `remove_<name_of_one_file>`); by default it is *attachment_name* without a trailing "s".
      macro has_many_attached_files(attachment_name, uploaded_with = Gemma::Uploader, name_of_one_file = nil)
        {% state = "_#{attachment_name.id}_attachments".id %}
        {% column = "#{attachment_name.id}_data".id %}
        {% name_of_one_file = (name_of_one_file || attachment_name.id.stringify.gsub(/s$/, "")).id %}

        column {{ column }} : Array(Gemma::StoredFile)?, converter: Gemma::Grant::ConvertListOfAttachedFilesForDatabaseColumn, column_type: "TEXT"

        @[JSON::Field(ignore: true)]
        @[YAML::Field(ignore: true)]
        @{{ state }} : Gemma::Grant::TrackedListOfAttachedFiles?

        private def {{ state }} : Gemma::Grant::TrackedListOfAttachedFiles
          @{{ state }} ||= Gemma::Grant::TrackedListOfAttachedFiles.new(Proc(Gemma::FileAttachment).new { {{ uploaded_with }}::FileAttachment.new }, new_record? ? nil : {{ column }})
        end

        # Replaces every {{ attachment_name.id }} with *list_of_files* (uploads or cached
        # references). The old files are deleted after the save commits.
        def list_of_{{ attachment_name.id }}=(list_of_files : Array) : Nil
          {{ state }}.replace_all_files_with(list_of_files)
        end

        def list_of_{{ attachment_name.id }} : Array(Gemma::StoredFile)
          {{ state }}.list_of_files
        end

        # Caches *value* and adds it to the list. Stored on `save`.
        def add_{{ name_of_one_file }}(file) : Nil
          {{ state }}.add_file(file)
        end

        # Takes *file* out of the list. It is deleted after the save commits;
        # without a save, nothing is deleted.
        def remove_{{ name_of_one_file }}(file : Gemma::StoredFile) : Nil
          {{ state }}.remove_file(file)
        end

        # Empties the list. The files are deleted after the save commits.
        def remove_all_{{ attachment_name.id }} : Nil
          {{ state }}.remove_all_files
        end

        def have_{{ attachment_name.id }}_changed? : Bool
          {{ state }}.has_changed?
        end

        # :nodoc:
        def _gemma_files_for_{{ attachment_name.id }}
          list_of_{{ attachment_name.id }}
        end

        support_previous_list_names({{ attachment_name }}, {{ name_of_one_file }})

        after_find { {{ state }} }
        before_save :_prepare_{{ attachment_name.id }}_attachments
        after_save_commit :_commit_{{ attachment_name.id }}_attachments
        after_destroy_commit :_destroy_{{ attachment_name.id }}_attachments

        private def _prepare_{{ attachment_name.id }}_attachments : Nil
          attachments = {{ state }}
          unless ({{ column }} || [] of Gemma::StoredFile).to_json == attachments.expected_column.to_json
            abort!("{{ column }} was set directly; use list_of_{{ attachment_name.id }}=, add_{{ name_of_one_file }} or remove_{{ name_of_one_file }} instead")
          end
          return unless attachments.has_changed?

          entry = attachments.move_files_before_save({{ column }} || [] of Gemma::StoredFile)
          self.{{ column }} = attachments.snapshot(entry.written)
          ::Grant::Transaction.enqueue_pending_callback(
            Proc(Nil).new { },
            Proc(Nil).new { self.{{ column }} = attachments.restore_state_after_rollback(entry) }
          )
        end

        private def _commit_{{ attachment_name.id }}_attachments : Nil
          {{ state }}.delete_replaced_files_after_commit
        end

        private def _destroy_{{ attachment_name.id }}_attachments : Nil
          {{ state }}.delete_all_files_after_record_is_deleted
        end
      end
    end
  end
end
