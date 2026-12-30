require "../../spec_helper"
require "../../../src/gemma/uploader_features/record_image_dimensions"

class UploaderWithDimensions < Gemma::Uploader
  include Gemma::UploaderFeatures::RecordImageDimensions
end

class UploaderWithIdentify < Gemma::Uploader
  include Gemma::UploaderFeatures::RecordImageDimensions

  def self.tool_used_to_read_dimensions : Gemma::UploaderFeatures::RecordImageDimensions::DimensionsTool
    Gemma::UploaderFeatures::RecordImageDimensions::DimensionsTool::IdentifyCommand
  end
end

describe Gemma::UploaderFeatures::RecordImageDimensions do
  before_each { reset_storages }

  describe "uploading" do
    it "stores width and height as integers" do
      uploaded_file = UploaderWithDimensions.upload_to_storage_named("permanent", image("320x180.jpg"))

      uploaded_file.width_in_pixels.should eq(320)
      uploaded_file.height_in_pixels.should eq(180)
    end

    it "stores a file that is not an image without dimensions" do
      uploaded_file = UploaderWithDimensions.upload_to_storage_named("permanent", fakeio("not an image"))

      uploaded_file.dimensions_in_pixels.should be_nil
      uploaded_file.exists_in_storage?.should be_true
    end

    it "leaves the base uploader without dimensions" do
      Gemma.upload_to_storage_named("permanent", image).dimensions_in_pixels.should be_nil
    end
  end

  context "with the header analyzer" do
    it "extracts image dimensions" do
      UploaderWithDimensions.read_dimensions_in_pixels_of(image).should eq({300, 300})
    end

    it "fails without image data" do
      expect_raises(Gemma::FileAnalysisFailedError, "cannot read image dimensions") do
        UploaderWithDimensions.read_dimensions_in_pixels_of(fakeio)
      end
    end
  end

  context "with the identify analyzer" do
    it "extracts image dimensions", tags: "imagemagick" do
      UploaderWithIdentify.read_dimensions_in_pixels_of(image).should eq({300, 300})
      UploaderWithIdentify.read_dimensions_in_pixels_of(fixture("progressive.jpg")).should eq({40, 30})
    end

    it "fails without image data" do
      expect_raises(Gemma::FileAnalysisFailedError, "cannot read image dimensions") do
        UploaderWithIdentify.read_dimensions_in_pixels_of(fakeio)
      end
    end

    it "stores an upload's dimensions", tags: "imagemagick" do
      UploaderWithIdentify.upload_to_storage_named("permanent", fixture("lossy.webp")).dimensions_in_pixels.should eq({40, 30})
    end
  end
end
