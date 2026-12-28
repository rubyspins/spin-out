# frozen_string_literal: true

# Sends reports to a fake Sentry, on CRuby and natively.
#
#   ruby e2e/run.rb [NATIVE_CLIENT]     # bin/verify builds the client and runs both
require "json"
require "open3"
require "openssl"
require "rbconfig"
require "socket"
require "tmpdir"

ROOT = File.expand_path("..", __dir__)
CRUBY = [RbConfig.ruby, "-I#{ROOT}/lib", "#{ROOT}/e2e/client.rb"].freeze

TRICKLE = "trickle"

# Answers every request with reply, or never when reply is nil. TRICKLE sends a body without end.
class FakeSentry
  attr_reader :dsn, :bodies, :heads

  def initialize(reply, scheme = "http")
    @tcp = TCPServer.new("127.0.0.1", 0)
    @reply = reply
    @bodies = []
    @heads = []
    @server = scheme == "https" ? OpenSSL::SSL::SSLServer.new(@tcp, self_signed) : @tcp
    @dsn = "#{scheme}://key@127.0.0.1:#{@tcp.addr[1]}/42"
    @thread = Thread.new { serve }
  end

  def stop
    @thread.kill
    @tcp.close
  end

  private

  def serve
    loop do
      client = @server.accept
      Thread.new { answer(client) }
    rescue OpenSSL::SSL::SSLError, SystemCallError
      next
    end
  end

  def answer(client)
    head = +""
    while (line = client.gets) && line != "\r\n"
      head << line
    end
    @heads << head
    @bodies << client.read(head[/content-length: (\d+)/i, 1].to_i)
    return if @reply.nil?

    return trickle(client) if @reply == TRICKLE

    client.write("HTTP/1.1 #{@reply}\r\ncontent-length: 2\r\nconnection: close\r\n\r\n{}")
    client.close
  end

  def trickle(client)
    client.write("HTTP/1.1 200 OK\r\ncontent-length: 100000000\r\n\r\n")
    loop do
      client.write("x")
      sleep 0.1
    end
  rescue SystemCallError
    client.close
  end

  def self_signed
    key = OpenSSL::PKey::EC.generate("prime256v1")
    cert = OpenSSL::X509::Certificate.new
    cert.subject = cert.issuer = OpenSSL::X509::Name.parse("/CN=127.0.0.1")
    cert.not_before = Time.now - 60
    cert.not_after = Time.now + 3600
    cert.public_key = key
    cert.serial = 1
    cert.sign(key, "SHA256")
    context = OpenSSL::SSL::SSLContext.new
    context.add_certificate(cert, key)
    context
  end
end

# One scenario's client, spool and checks.
class Run
  attr_reader :errors

  def initialize(name, command)
    @name = name
    @command = command
    @errors = []
    @spool = File.join(Dir.mktmpdir, "spool")
  end

  def client(dsn, *args)
    out, err, = Open3.capture3(*@command, dsn, @spool, *args.map(&:to_s))
    check("the log holds no private text", true, !err.include?("MARKER") && !err.include?("key@"))
    out.to_i
  end

  def check(what, expected, actual)
    @errors << "#{@name}: #{what}: expected #{expected.inspect}, got #{actual.inspect}" unless expected == actual
  end

  def waiting = Dir.glob(File.join(@spool, "*.event")).length
  def resume = File.delete(File.join(@spool, "pause"))
  def file(name) = File.join(@spool, name)
end

def with(reply, *scheme)
  server = FakeSentry.new(reply, *scheme)
  yield server
ensure
  server.stop
end

SCENARIOS = {
  "accepted" => lambda do |run|
    with("200 OK") do |server|
      run.check("written", 3, run.client(server.dsn, "capture", 3))
      run.check("sent", 3, run.client(server.dsn, "deliver"))
      run.check("waiting", 0, run.waiting)
      head, item, event = server.bodies.first.lines(chomp: true)
      run.check("length", event.bytesize, JSON.parse(item)["length"])
      run.check("id", JSON.parse(head)["event_id"], JSON.parse(event)["event_id"])
      run.check("private text", false, server.bodies.join.include?("MARKER"))
      run.check("request", "POST /api/42/envelope/ HTTP/1.1", server.heads.first.lines(chomp: true).first)
      run.check("key", true, server.heads.first.include?("sentry_key=key"))
    end
  end,
  "10,000 errors" => lambda do |run|
    with("200 OK") do |server|
      run.check("written", 100, run.client(server.dsn, "capture", 10_000)) # 20 routes, 5 each
    end
  end,
  "429, then a restart" => lambda do |run|
    with("429 Too Many Requests\r\nretry-after: 600") do |server|
      run.client(server.dsn, "capture", 3)
      2.times { run.check("sent", 0, run.client(server.dsn, "deliver")) }
      run.check("requests", 1, server.bodies.length)
      run.check("waiting", 3, run.waiting)
    end
    run.resume
    with("200 OK") { |server| run.check("sent later", 3, run.client(server.dsn, "deliver")) }
  end,
  "refused reports" => lambda do |run|
    with("403 Forbidden") do |server|
      run.client(server.dsn, "capture", 2)
      run.check("sent", 0, run.client(server.dsn, "deliver"))
      run.check("waiting", 0, run.waiting)
    end
  end,
  "server down" => lambda do |run|
    server = FakeSentry.new("200 OK")
    server.stop
    run.client(server.dsn, "capture", 2)
    run.check("sent", 0, run.client(server.dsn, "deliver"))
    run.check("waiting", 2, run.waiting)
  end,
  "slow server" => lambda do |run|
    with(nil) do |server|
      run.client(server.dsn, "capture", 2)
      run.check("sent", 0, run.client(server.dsn, "deliver"))
      run.check("requests", 1, server.bodies.length)
      run.check("waiting", 1, run.waiting)
    end
  end,
  "endless answer" => lambda do |run|
    with(TRICKLE) do |server|
      run.client(server.dsn, "capture", 2)
      started = Time.now
      run.client(server.dsn, "deliver")
      run.check("stopped in time", true, Time.now - started < 30)
      run.check("waiting", 1, run.waiting)
    end
  end,
  "bad certificate" => lambda do |run|
    with("200 OK", "https") do |server|
      run.client(server.dsn, "capture", 1)
      run.check("sent", 0, run.client(server.dsn, "deliver"))
      run.check("requests", 0, server.bodies.length)
      run.check("waiting", 1, run.waiting)
    end
  end,
  "corrupt file" => lambda do |run|
    with("200 OK") do |server|
      run.client(server.dsn, "capture", 1)
      File.write(run.file("#{Time.now.to_i}-#{"f" * 32}.event"), "\xff{cut")
      run.check("sent", 1, run.client(server.dsn, "deliver"))
      run.check("waiting", 0, run.waiting)
    end
  end,
  "no spool directory" => lambda do |run|
    File.write(File.dirname(run.file("x")), "a file, not a directory")
    with("200 OK") do |server|
      run.check("written", 0, run.client(server.dsn, "capture", 1))
      run.check("sent", 0, run.client(server.dsn, "deliver"))
    end
  end,
  "two senders" => lambda do |run|
    with("200 OK") do |server|
      run.client(server.dsn, "capture", 60)
      sent = Array.new(4) { Thread.new { run.client(server.dsn, "deliver") } }.sum(&:value)
      ids = server.bodies.map { |body| JSON.parse(body.lines.first)["event_id"] }
      run.check("sent and requests", [60, 60], [sent, ids.length])
      run.check("distinct", 60, ids.uniq.length)
    end
  end
}.freeze

commands = { "CRuby" => CRUBY }
commands["native"] = [File.expand_path(ARGV[0])] if ARGV[0]

# Puma: the parent's sender thread, and the one a forked worker starts at its first error.
# The workers are forked while the parent sends, and one must still be able to send.
def background_errors
  require_relative "../lib/spin_out"
  dir = Dir.mktmpdir
  with("200 OK") do |server|
    SpinOut.setup(dsn: server.dsn, spool: dir)
    SpinOut.start(every: 0.01)
    failed = (1..5).reject { |i| worker_sends?(dir, i) }
    return ["background: workers #{failed} sent nothing"] unless failed.empty?

    sent?(dir) && server.bodies.length == 10 ? [] : ["background: #{server.bodies.length} requests, expected 10"]
  end
end

def worker_sends?(dir, number)
  SpinOut.capture(RuntimeError.new, route: "/parent/#{number}")
  Process.wait(fork do
    SpinOut.capture(RuntimeError.new, route: "/worker/#{number}")
    exit!(sent?(dir) ? 0 : 1)
  end)
  Process.last_status.success?
end

def sent?(dir)
  1000.times do
    return true if Dir.glob("#{dir}/*.event").empty?

    sleep 0.01
  end
  false
end

errors = commands.flat_map do |runtime, command|
  SCENARIOS.map do |name, scenario|
    Thread.new do
      run = Run.new("#{runtime}, #{name}", command)
      scenario.call(run)
      run.errors
    end
  end
end.flat_map(&:value)
errors += background_errors
abort errors.join("\n") unless errors.empty?
puts "#{SCENARIOS.length} scenarios pass on #{commands.keys.join(" and ")}"
