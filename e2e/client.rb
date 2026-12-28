# frozen_string_literal: true

# The app side of e2e/run.rb: client DSN SPOOL capture COUNT | deliver
require "spin_out"

SpinOut.setup(dsn: ARGV[0], spool: ARGV[1])
if ARGV[2] == "capture"
  written = 0
  ARGV[3].to_i.times do |i|
    raise ArgumentError, "MARKER"
  rescue ArgumentError => e
    written += 1 if SpinOut.capture(e, method: "GET", route: "/r/#{i % 20}")
  end
  puts written
else
  puts SpinOut.deliver
end
