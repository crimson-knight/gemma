module Gemma
  # Holds the storage adapters configured at boot.
  class Settings
    property temporary_storage : Storage::Base?
    property permanent_storage : Storage::Base?
    @additional_storages_by_name = Hash(String, Storage::Base).new

    # :nodoc:
    def self.canonical_storage_name(storage_name : String) : String
      case storage_name
      when "cache" then "temporary"
      when "store" then "permanent"
      else              storage_name
      end
    end

    # Registers another adapter while protecting the names used in saved rows.
    def register_additional_storage_named(storage_name : String, storage : Storage::Base) : Nil
      case self.class.canonical_storage_name(storage_name)
      when "temporary", "permanent"
        raise ArgumentError.new("Storage name #{storage_name.inspect} is reserved for temporary_storage or permanent_storage")
      end
      @additional_storages_by_name[storage_name] = storage
    end

    # :nodoc:
    def storage_named?(storage_name : String) : Storage::Base?
      case self.class.canonical_storage_name(storage_name)
      when "temporary" then temporary_storage
      when "permanent" then permanent_storage
      else                  @additional_storages_by_name[storage_name]?
      end
    end
  end

  # :nodoc:
  SHARED_SETTINGS = Settings.new
end
