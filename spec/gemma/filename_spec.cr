require "../spec_helper"

describe Gemma::Filename do
  describe ".remove_unsafe_characters_from" do
    it "keeps an ordinary filename" do
      Gemma::Filename.remove_unsafe_characters_from("résumé photo.JPG").should eq("résumé photo.JPG")
    end

    it "keeps only the last path segment" do
      Gemma::Filename.remove_unsafe_characters_from("../../etc/passwd").should eq("passwd")
      Gemma::Filename.remove_unsafe_characters_from("C:\\Users\\me\\photo.png").should eq("photo.png")
    end

    it "removes control characters and bidi overrides" do
      Gemma::Filename.remove_unsafe_characters_from("a\nb\u0000c.txt").should eq("abc.txt")
      Gemma::Filename.remove_unsafe_characters_from("invoice\u202Efdp.exe").should eq("invoicefdp.exe")
    end

    it "gives nil when nothing usable is left" do
      Gemma::Filename.remove_unsafe_characters_from(nil).should be_nil
      Gemma::Filename.remove_unsafe_characters_from("   ").should be_nil
      Gemma::Filename.remove_unsafe_characters_from("uploads/..").should be_nil
    end

    it "cuts a long name to 255 bytes and keeps the extension" do
      sanitized = Gemma::Filename.remove_unsafe_characters_from("é" * 300 + ".jpeg")

      sanitized.should_not be_nil
      if sanitized
        sanitized.bytesize.should be <= 255
        sanitized.valid_encoding?.should be_true
        sanitized.should end_with(".jpeg")
      end
    end
  end
end
