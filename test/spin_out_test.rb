# frozen_string_literal: true

# Runs on CRuby and natively, and prints the same on both. Sending is in e2e/run.rb.
require "spin_out"
require "json"
require "tmpdir"

puts "version=#{SpinOut::VERSION} init_count=#{SpinOut.init_count}"

def wrong(dsn)
  SpinOut::Dsn.parse(dsn)
  "accepted"
rescue ArgumentError => e
  "#{e.message}#{" and has a cause" if e.cause}"
end

puts SpinOut::Dsn.parse("https://key@sentry.example/42").uri
puts SpinOut::Dsn.parse("https://key:secret@example.com:8443/errors/7").uri
puts SpinOut::Dsn.parse("https://key:secret@example.com:8443/errors/7").key
["nonsense", "ftp://k@h/1", "https://example.com/1", "https://key@example.com", "https://key@example.com/", "http://a b/1"].each { |dsn| puts wrong(dsn) }

puts "off setup=#{SpinOut.setup(dsn: nil)} capture=#{SpinOut.capture(RuntimeError.new("x"))} deliver=#{SpinOut.deliver}"

report = SpinOut::Report.new("app@1", "test", "/app/", false)
trace = ["/app/lib/a.rb:3:in 'A#b'", "/gems/x/lib/road.rb:9:in `Road#c'", "/app/vendor/v.rb:5:in 'V.d'", "/app/main.rb:in `<main>'",
         "<internal:kernel>:18:in 'Kernel#loop'", "/apple/secret.rb:1"]
report.frames(trace).each { |frame| puts JSON.generate(frame) }
puts report.frames(Array.new(5000) { |i| "/app/a.rb:#{i}:in 'x'" }).length

nowhere = SpinOut::Report::Place.new("", "", "")
error = RuntimeError.new("MARKER")
event = JSON.parse(report.build("a" * 32, error, SpinOut::Report::Place.new("GET", "/posts/:id", "r\xff1"), 3))
event.delete("timestamp")
puts JSON.generate(event)

loud = SpinOut::Report.new("", "test", "/app/", true)
puts JSON.parse(loud.build("b" * 32, RuntimeError.new("é\xff" * 2000), nowhere, 0))["exception"]["values"][0]["value"].length
begin
  begin
    raise KeyError, "first"
  rescue KeyError
    raise ArgumentError, "second"
  end
rescue ArgumentError => e
  values = JSON.parse(loud.build("c" * 32, e, nowhere, 0))["exception"]["values"]
  puts(values.map { |value| "#{value["type"]}: #{value["value"]}" }.join(", "))
end

limiter = SpinOut::Limiter.new
puts "allowed=#{(1..10_000).count { limiter.allow?("same", 60) }} dropped=#{limiter.dropped}"
puts "next minute=#{limiter.allow?("same", 120)} other=#{limiter.allow?("other", 120)}"
puts "kinds=#{(1..1000).count { |i| limiter.allow?("kind #{i}", 180) }}"

[[200, "", ""], [429, "", ""], [429, "7", ""], [429, "Wed, 21 Oct 2026 07:28:00 GMT", ""], [503, "9", ""], [200, "", "60:error;default:org"],
 [200, "", "60:transaction:key, 30::org"], [429, "", "60:transaction:key"], [429, "999999", ""]].each do |status, wait, limits|
  puts "pause #{status} #{wait.inspect} #{limits.inspect}: #{SpinOut::Sender.pause_for(status, wait, limits)}"
end

Dir.mktmpdir do |dir|
  spool = SpinOut::Spool.new(File.join(dir, "spool"))
  spool.prepare
  puts "mode=#{(File.stat(File.join(dir, "spool")).mode & 0o777).to_s(8)}"
  id = "d" * 32
  body = "{\"event_id\":\"#{id}\"}"
  puts "written=#{spool.write(id, body)} big=#{spool.write(id, "x" * 300_000)}"
  name = spool.waiting.first.to_s
  puts "read=#{spool.read(name) == body} mode=#{(File.stat(File.join(dir, "spool", name)).mode & 0o777).to_s(8)}"
  File.write(File.join(dir, "spool", name), "{\"event_id\":\"#{id}\",\"cut")
  puts "corrupt=#{spool.read(name).inspect}"
  File.write(File.join(dir, "spool", "1000000000-#{"e" * 32}.event"), "old")
  File.write(File.join(dir, "spool", "1000000000-#{"e" * 32}.new"), "old")
  File.write(File.join(dir, "spool", "notes.txt"), "not ours")
  puts "waiting=#{spool.waiting.length} left=#{Dir.children(File.join(dir, "spool")).length}"
  200.times { |i| spool.write(i.to_s.rjust(32, "0"), body) }
  puts "full=#{Dir.children(File.join(dir, "spool")).length}"
  spool.pause(10, 1000)
  puts "paused=#{spool.paused?(1009)} later=#{spool.paused?(1010)}"
  spool.exclusively { spool.exclusively { puts "two senders" } }
  child = 0
  spool.exclusively do
    child = fork do
      sleep 2
      exit!(0)
    end
  end
  spool.exclusively { puts "free although a forked process has the lock file open" }
  Process.wait(child)
end

class Later < StandardError; end
Dir.mktmpdir do |dir|
  puts "on=#{SpinOut.setup(dsn: "http://key@127.0.0.1:9/1", spool: File.join(dir, "s"))}"
  puts SpinOut.watch("ok") { 5 }
  [Later, ArgumentError].each do |type|
    SpinOut.watch("job", except: [Later]) { raise type, "MARKER" }
  rescue StandardError => e
    puts "#{e.class} reports=#{Dir.children(File.join(dir, "s")).length}"
  end
  puts "nil route=#{SpinOut.capture(RuntimeError.new("x"), method: nil, route: nil, request_id: nil)}"
  puts "same=#{(1..20).count { SpinOut.capture(RuntimeError.new("x"), route: "/a") }} dropped=#{SpinOut.dropped}"
  puts "made-up methods=#{(1..20).count { |i| SpinOut.capture(RuntimeError.new("x"), method: "MARKER#{i}", route: "/b") }}"
  puts "leaks=#{Dir.glob(File.join(dir, "s", "*")).count { |file| File.read(file).include?("MARKER") }}"
end
