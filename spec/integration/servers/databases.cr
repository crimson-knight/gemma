require "./support"

# The same saves on every database Grant supports. SQLite always runs. The
# servers are compiled in when their address is set:
#
#   GEMMA_PG_URL=postgres://gemma@127.0.0.1:5432/gemma \
#   GEMMA_MYSQL_URL="mysql://root:gemma-spec@127.0.0.1:3306/gemma" \
#     crystal-alpha spec spec/integration/servers
#
# The MySQL user has to read performance_schema.data_lock_waits and, to make the
# server refuse a COMMIT, hold SYSTEM_VARIABLES_ADMIN.
SERVER_SPEC_DATABASE_PATH = ENV["GEMMA_STOPPED_SAVE_SQLITE"]? || File.join(Dir.tempdir, "gemma-servers-#{Process.pid}.db")
Grant::Connections << Grant::Adapter::Sqlite.new(name: "local_file", url: "sqlite3:#{SERVER_SPEC_DATABASE_PATH}")
define_listings("LocalFile", local_file)
Spec.after_suite do
  {"", "-wal", "-shm"}.each { |suffix| File.delete?(SERVER_SPEC_DATABASE_PATH + suffix) }
end
SaveInAnotherProgram.perform(LocalFileListing) if ENV[SaveInAnotherProgram::DATABASE]? == "local_file"

{% if env("GEMMA_PG_URL") %}
  require "grant/adapter/pg"

  POSTGRES_URI   = URI.parse(ENV["GEMMA_PG_URL"])
  POSTGRES_PROXY = CommitProxy.new(POSTGRES_URI.host || "127.0.0.1", (POSTGRES_URI.port || 5432).to_u16)
  Grant::Connections << Grant::Adapter::Pg.new(name: "postgres", url: POSTGRES_URI.to_s)
  # Without prepared statements each COMMIT passes the proxy as text.
  Grant::Connections << Grant::Adapter::Pg.new(name: "postgres_lossy", url: address_through_proxy(POSTGRES_URI, POSTGRES_PROXY, "sslmode=disable&prepared_statements=false"))
  define_listings("Postgres", postgres)
  SaveInAnotherProgram.perform(PostgresListing) if ENV[SaveInAnotherProgram::DATABASE]? == "postgres"
  define_listings("LossyPostgres", postgres_lossy, postgres)
{% end %}

{% if env("GEMMA_MYSQL_URL") %}
  require "grant/adapter/mysql"

  MYSQL_URI   = URI.parse(ENV["GEMMA_MYSQL_URL"])
  MYSQL_PROXY = CommitProxy.new(MYSQL_URI.host || "127.0.0.1", (MYSQL_URI.port || 3306).to_u16)
  Grant::Connections << Grant::Adapter::Mysql.new(name: "mysql", url: MYSQL_URI.to_s)
  Grant::Connections << Grant::Adapter::Mysql.new(name: "mysql_lossy", url: address_through_proxy(MYSQL_URI, MYSQL_PROXY, "ssl-mode=disabled"))
  define_listings("Mysql", mysql)
  SaveInAnotherProgram.perform(MysqlListing) if ENV[SaveInAnotherProgram::DATABASE]? == "mysql"
  define_listings("LossyMysql", mysql_lossy, mysql)
{% end %}

private def address_through_proxy(address : URI, proxy : CommitProxy, options : String) : String
  through_proxy = address.dup
  through_proxy.host = "127.0.0.1"
  through_proxy.port = proxy.port.to_i32
  through_proxy.query = options
  through_proxy.to_s
end

{% if env("GEMMA_PG_URL") %}
  class Grant::PG::Connection
    # :nodoc:
    def socket_to_the_server : IO
      connection.soc
    end
  end
{% end %}

{% if env("GEMMA_MYSQL_URL") %}
  class MySql::Connection
    # :nodoc:
    def socket_to_the_server : IO
      @socket
    end
  end
{% end %}

# Neither driver has a setting for this, so an example sets it on the socket.
def wait_for_answers_at_most(connection : DB::Connection, limit : Time::Span) : Nil
  socket = connection.socket_to_the_server if connection.responds_to?(:socket_to_the_server)
  raise "Expected a plain TCP connection" unless socket.is_a?(TCPSocket)
  socket.read_timeout = limit
end

def make_table(model : Grant::Base.class, columns : String) : Nil
  model.adapter.open do |connection|
    connection.exec "DROP TABLE IF EXISTS #{model.table_name}"
    connection.exec "CREATE TABLE #{model.table_name} (#{columns})"
  end
end

def content_of(file : Gemma::StoredFile?) : String
  file && file.exists_in_storage? ? file.open_for_reading(&.gets_to_end) : "(missing)"
end

def saved_listing(model : T.class) : T forall T
  listing = model.new(title: "first")
  listing.cover = IO::Memory.new("original")
  listing.save!
  listing
end
