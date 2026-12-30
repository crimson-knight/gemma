require "../../spec_helper"
require "json"
require "socket"
require "grant"
require "grant/adapter/sqlite/grant_engine"
require "../../../src/gemma/grant"

# Stops the save that writes to it at one chosen moment, and lets another fiber
# act before the save goes on.
class PausingStorage < Gemma::Storage::Memory
  property before_next_write : Proc(Nil)?

  def write_file(file_contents : IO, storage_location : String, metadata : Gemma::FileMetadata = Gemma::FileMetadata.new) : Nil
    if action = @before_next_write
      @before_next_write = nil
      action.call
    end
    super
  end
end

# Stands between a program and its database server. On request it ends the
# connection at COMMIT, before or after the server has carried it out.
class CommitProxy
  enum Loss
    None
    Commit
    Answer
  end

  property next_loss = Loss::None
  getter port : UInt16

  def initialize(@server_host : String, @server_port : UInt16)
    @listener = TCPServer.new("127.0.0.1", 0)
    @port = @listener.local_address.port.to_u16
    spawn do
      while client = @listener.accept?
        connect(client)
      end
    end
  end

  private def connect(client : TCPSocket) : Nil
    server = TCPSocket.new(@server_host, @server_port)
    client.sync = server.sync = true
    # Set once the server has the COMMIT whose answer must not come back.
    is_muted = false
    spawn do
      forward(client, server) do |bytes|
        next true if next_loss.none? || !String.new(bytes).includes?("COMMIT")
        loss = next_loss
        @next_loss = Loss::None
        is_muted = loss.answer?
      end
    end
    spawn { forward(server, client) { !is_muted } }
  end

  # Copies bytes until one side closes or the block answers false.
  private def forward(source : TCPSocket, target : TCPSocket, & : Bytes -> Bool) : Nil
    buffer = Bytes.new(65_536)
    while (count = source.read(buffer)) > 0
      bytes = buffer[0, count]
      break unless yield bytes
      target.write(bytes)
    end
  rescue IO::Error
    # The other side has closed.
  ensure
    source.close
    target.close
  end
end

# The two record classes that one connection is tried with. Both use the table
# *database*_listings, so a second connection can share the rows of a first.
macro define_listings(prefix, connection_name, database = nil)
  {% for writes_every_column in [false, true] %}
    class {{ prefix.id }}{{ writes_every_column ? "EveryColumn".id : "".id }}Listing < Grant::Base
      connection {{ connection_name }}
      table {{ (database || connection_name).id }}_listings
      partial_updates {{ !writes_every_column }}

      column id : Int64, primary: true
      column title : String?

      include Gemma::Grant::ModelWithAttachedFiles
      has_one_attached_file :cover
    end
  {% end %}
end

# Used by a program that has to stop in the middle of a save. It says so on its
# output, and then waits for the KILL.
module StopHere
  extend self

  # Log lines share the output, so a report starts with this.
  BEGINNING = "stopped here: "

  def report(message : String) : NoReturn
    STDOUT.puts "#{BEGINNING}#{message}"
    STDOUT.flush
    sleep
    raise "Expected to be stopped"
  end
end

class StorageThatStops < Gemma::Storage::FileSystem
  property? stops_after_write = false
  property? stops_before_delete = false

  def write_file(file_contents : IO, storage_location : String, metadata : Gemma::FileMetadata = Gemma::FileMetadata.new) : Nil
    super
    StopHere.report("copied") if stops_after_write?
  end

  def delete_file_at(storage_location : String) : Nil
    StopHere.report("committed") if stops_before_delete?
    super
  end
end

# What a new program finds after another one was stopped.
struct FoundAfterStop
  include JSON::Serializable

  getter cover : String
  getter list_of_stored_files : Array(String)

  def initialize(@cover : String, @list_of_stored_files : Array(String))
  end
end

# One save in a program of its own, so that KILL ends everything it had.
module SaveInAnotherProgram
  extend self

  STEP     = "GEMMA_STOPPED_SAVE_STEP"
  DATABASE = "GEMMA_STOPPED_SAVE_DATABASE"
  RECORD   = "GEMMA_STOPPED_SAVE_RECORD"
  FOLDER   = "GEMMA_STOPPED_SAVE_FOLDER"

  # The program's side. Nothing returns: the parent ends it.
  def perform(model : T.class) : NoReturn forall T
    folder = ENV[FOLDER]
    permanent = StorageThatStops.new(folder, subdirectory: "permanent")
    Gemma.configure do |config|
      config.temporary_storage = Gemma::Storage::FileSystem.new(folder, subdirectory: "temporary")
      config.permanent_storage = permanent
    end
    listing = model.find!(ENV[RECORD].to_i64)
    if ENV[STEP] == "look"
      cover = listing.cover
      content = cover && cover.exists_in_storage? ? cover.open_for_reading(&.gets_to_end) : "(missing)"
      files = Dir.glob(File.join(folder, "permanent", "**", "*")).select { |path| File.file?(path) }.map { |path| File.read(path) }.sort!
      StopHere.report(FoundAfterStop.new(content, files).to_json)
    end
    permanent.stops_after_write = ENV[STEP] == "copied"
    permanent.stops_before_delete = ENV[STEP] == "committed"
    listing.cover = IO::Memory.new("replacement")
    listing.save!
    StopHere.report("finished")
  end

  # The parent's side. Returns what the program reported before its KILL.
  def run_until_stop(step : String, database : String, record_id : Int64, folder : String) : String
    path = Process.executable_path || raise "Expected the path of this program"
    environment = {STEP => step, DATABASE => database, RECORD => record_id.to_s, FOLDER => folder}
    process = Process.new(path, env: environment, output: :pipe, error: :inherit)
    process.output.read_timeout = 20.seconds
    report = process.output.each_line.find(&.starts_with?(StopHere::BEGINNING))
    raise "Expected a report from the stopped program" unless report
    report.lchop(StopHere::BEGINNING)
  ensure
    if process
      process.signal(:kill) unless process.terminated?
      process.wait.success?.should be_false
      Dir.glob(File.join(Dir.tempdir, "gemma-*-#{process.pid}.db*")).each { |leftover| File.delete?(leftover) }
    end
  end
end
