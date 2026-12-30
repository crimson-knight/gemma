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
# connection at COMMIT, before or after the server has carried it out, or it
# keeps the connection and holds the answer back.
class CommitProxy
  enum Loss
    None
    Commit
    Answer
    Silence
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
    # What becomes of the server's answers once it has the chosen COMMIT.
    loss = Loss::None
    spawn do
      forward(client, server) do |bytes|
        next bytes if next_loss.none? || !String.new(bytes).includes?("COMMIT")
        loss = next_loss
        @next_loss = Loss::None
        bytes unless loss.commit?
      end
    end
    spawn do
      forward(server, client) do |bytes|
        next bytes if loss.none?
        Bytes.empty if loss.silence?
      end
    end
  end

  # Copies what the block makes of the bytes, until one side closes or the block
  # answers `nil`.
  private def forward(source : TCPSocket, target : TCPSocket, & : Bytes -> Bytes?) : Nil
    buffer = Bytes.new(65_536)
    while (count = source.read(buffer)) > 0
      break unless bytes = yield buffer[0, count]
      target.write(bytes)
    end
  rescue IO::Error
    # The other side has closed.
  ensure
    source.close
    target.close
  end
end

# Fails one COMMIT of the next save, with the connection left open.
module NextCommit
  # Runs right before the COMMIT is sent, with its connection.
  class_property before_it_is_sent : Proc(DB::Connection, Nil)?
  # Raised in place of the answer, after the database has stored the row.
  class_property error_after_it_is_stored : Exception?
  # The connection that the chosen COMMIT used.
  class_property connection : DB::Connection?

  def self.send(connection : DB::Connection, & : -> DB::ExecResult) : DB::ExecResult
    action, @@before_it_is_sent = @@before_it_is_sent, nil
    error, @@error_after_it_is_stored = @@error_after_it_is_stored, nil
    @@connection = connection if action || error
    action.try(&.call(connection))
    result = yield
    raise error if error
    result
  end
end

abstract class DB::Statement
  private def perform_exec_and_release(args : Enumerable) : ExecResult
    return previous_def unless command == "COMMIT"
    NextCommit.send(connection) { previous_def }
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
