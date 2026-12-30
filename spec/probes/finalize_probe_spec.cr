require "../spec_helper"

# followup-10-evidence/finalize_probe.cr: `FileAttachment#finalize` doubled as the
# GC finalizer, so collecting an abandoned attacher promoted its file. The
# probe runs in its own process because, while the defect was open, a
# collection that ran those finalizers could spin inside the collector and
# never return (seen while porting the suite: `GC_finish_collection` at 100%
# CPU), which hung the whole spec run.
describe "finalize probe" do
  it "writes nothing to permanent storage when abandoned attachers are collected" do
    result = SnippetCompiler.run <<-'CRYSTAL'
      require "gemma"

      STORE = Gemma::Storage::Memory.new
      Gemma.configure do |config|
        config.temporary_storage = Gemma::Storage::Memory.new
        config.permanent_storage = STORE
      end

      def abandon_cached_attachers(count : Int32) : Nil
        count.times do
          attacher = Gemma::FileAttachment.new
          attacher.attach_new_upload(IO::Memory.new("abandoned upload"))
        end
      end

      abandon_cached_attachers(20)
      5.times { GC.collect }
      stored_count = STORE.contents_by_storage_location.size
      puts "store objects after GC: #{stored_count}"
      exit(stored_count == 0 ? 0 : 1)
      CRYSTAL

    result.output.should contain("store objects after GC: 0")
    result.exit_code.should eq(0)
  end
end
