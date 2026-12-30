# Compatibility through the 0.x series. Remove in 1.0.0.
module Gemma
  @[Deprecated("Use `SHARED_SETTINGS` instead")]
  SETTINGS    = SHARED_SETTINGS
  @[Deprecated("Use `NUMBER_OF_BYTES_READ_TO_DETECT_THE_FILE_TYPE` instead")]
  SNIFF_BYTES = NUMBER_OF_BYTES_READ_TO_DETECT_THE_FILE_TYPE
  @[Deprecated("Use `find_storage_named` instead")]
  def self.find_storage(name storage_name : String) : Storage::Base
    find_storage_named(storage_name)
  end

  class Settings
    @[Deprecated("Use `temporary_storage, permanent_storage or register_additional_storage_named` instead")]
    def storages : StorageAccess
      StorageAccess.new(self)
    end

    @[Deprecated("Use `temporary_storage, permanent_storage and register_additional_storage_named` instead")]
    def storages=(storages_by_name : Hash(String, Storage::Base)) : Nil
      self.temporary_storage = nil
      self.permanent_storage = nil
      @additional_storages_by_name.clear
      access = StorageAccess.new(self)
      storages_by_name.each { |storage_name, storage| access[storage_name] = storage }
    end

    # :nodoc:
    struct StorageAccess
      def initialize(@settings : Settings)
      end

      def []?(storage_name : String) : Storage::Base?
        @settings.storage_named?(storage_name)
      end

      def [](storage_name : String) : Storage::Base
        self[storage_name]? || raise KeyError.new("Missing hash key: #{storage_name.inspect}")
      end

      def has_key?(storage_name : String) : Bool
        !self[storage_name]?.nil?
      end

      def []=(storage_name : String, storage : Storage::Base) : Storage::Base
        case Settings.canonical_storage_name(storage_name)
        when "temporary" then @settings.temporary_storage = storage
        when "permanent" then @settings.permanent_storage = storage
        else                  @settings.register_additional_storage_named(storage_name, storage)
        end
        storage
      end
    end
  end
end
