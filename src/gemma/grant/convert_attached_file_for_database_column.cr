require "json"

module Gemma
  module Grant
    # Stores an attachment as its JSON in a TEXT column:
    # `{"id": "...", "storage_key": "permanent", "metadata": {...}}`.
    # `has_one_attached_file` declares its column with it.
    # :nodoc:
    module ConvertAttachedFileForDatabaseColumn
      extend self

      def to_db(value : Gemma::StoredFile?) : ::Grant::Columns::Type
        value.try(&.original_column_text) || value.try(&.to_json)
      end

      def from_db(value : ::Grant::Columns::Type) : Gemma::StoredFile?
        case value
        when String then read_column(value)
        when Slice  then read_column(String.new(value))
        end
      end

      def from_rs(result : ::DB::ResultSet) : Gemma::StoredFile?
        json = result.read(String?)
        read_column(json) if json
      end

      private def read_column(json : String) : Gemma::StoredFile
        stored = Gemma::StoredFile.from_json(json)
        stored.with_original_column_text(json)
      end
    end

    # Stores a list of attachments as a JSON array in a TEXT column.
    # `has_many_attached_files` declares its column with it.
    # :nodoc:
    module ConvertListOfAttachedFilesForDatabaseColumn
      extend self

      def to_db(value : Array(Gemma::StoredFile)?) : ::Grant::Columns::Type
        value.try(&.first?).try(&.original_list_column_text) || value.try(&.to_json)
      end

      def from_db(value : ::Grant::Columns::Type) : Array(Gemma::StoredFile)?
        case value
        when String then read_column(value)
        when Slice  then read_column(String.new(value))
        end
      end

      def from_rs(result : ::DB::ResultSet) : Array(Gemma::StoredFile)?
        json = result.read(String?)
        read_column(json) if json
      end

      private def read_column(json : String) : Array(Gemma::StoredFile)
        stored = Array(Gemma::StoredFile).from_json(json)
        # A list snapshot used for writing changed files has no original text.
        # Keep the original only on the first member so the other members
        # can be reused independently and the source is retained just once.
        if first_file = stored.first?
          stored[0] = first_file.with_original_list_column_text(json)
        end
        stored
      end
    end
  end
end
