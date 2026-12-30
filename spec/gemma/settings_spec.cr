require "../spec_helper"

private class SettingsSpecUploader < Gemma::Uploader
end

describe Gemma::Settings do
  describe "Gemma.configure" do
    it "yields the settings that Gemma.settings returns" do
      yielded_settings = nil
      Gemma.configure { |config| yielded_settings = config }

      yielded_settings.should be(Gemma.settings)
    end
  end

  describe "Gemma.find_storage_named" do
    it "raises Gemma::StorageNotConfiguredError for an unknown name" do
      expect_raises(Gemma::StorageNotConfiguredError, %(storage "nowhere" isn't registered)) { Gemma.find_storage_named("nowhere") }
    end
  end

  describe "uploader subclasses" do
    it "share Gemma's storages" do
      SettingsSpecUploader.new("permanent").storage_written_to.should be(Gemma.settings.permanent_storage)
    end
  end
end
