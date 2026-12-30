require "../spec_helper"

# followup-10-evidence/dims_probe.cr: an uploader with RecordImageDimensions
# returned the base `Gemma::StoredFile`, and the plugin's typed `width`
# reader did not compile.
describe "dims probe" do
  it "gives an uploader's files a typed width and height" do
    result = SnippetCompiler.run <<-CRYSTAL
      require "gemma"

      class AvatarUploader < Gemma::Uploader
        include Gemma::UploaderFeatures::RecordImageDimensions
      end

      Gemma.configure { |config| config.permanent_storage = Gemma::Storage::Memory.new }
      file = AvatarUploader.upload_to_storage_named("permanent", File.open("spec/support/300x300.png"))
      width : UInt32? = file.metadata.width_in_pixels
      height : UInt32? = file.metadata.height_in_pixels
      exit(width == 300 && height == 300 ? 0 : 1)
      CRYSTAL

    result.exit_code.should eq(0)
  end
end
