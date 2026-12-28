# frozen_string_literal: true

require_relative "spin_out/version"
require_relative "spin_out/dsn"
require_relative "spin_out/report"
require_relative "spin_out/limiter"
require_relative "spin_out/spool"
require_relative "spin_out/sender"

# Error reports for Road apps, sent to a server that speaks Sentry's protocol.
#
#   SpinOut.setup(dsn: ENV["SENTRY_DSN"], release: VERSION, root: __dir__)
#   error { |e| SpinOut.capture(e, method: req.method, request_id: request_id) }
#   server.every(5) { SpinOut.deliver }
#
# capture writes a file, and deliver, in another process, sends it.
module SpinOut
  METHODS = %w[GET HEAD POST PUT PATCH DELETE OPTIONS].freeze

  @init_count = (@init_count || 0) + 1
  @report = nil
  @spool = nil
  @sender = nil
  @limiter = Limiter.new
  @thread = nil
  @interval = 0

  def self.init_count = @init_count

  # Without a DSN everything here does nothing. A wrong DSN raises ArgumentError. When the
  # spool directory can't be made, it says so on stderr and stays off.
  #
  # root: the app's directory. Paths are reported relative to it.
  # messages: true also sends exception messages, which can hold personal data.
  #
  # :reek:BooleanParameter
  # :reek:LongParameterList
  def self.setup(dsn:, release: "", environment: "production", spool: "tmp/reports", root: Dir.pwd, messages: false)
    @spool = nil
    return false if dsn.to_s.empty?

    target = Dsn.parse(dsn.to_s)
    @report = Report.new(release.to_s, environment.to_s, "#{File.expand_path(root)}/", messages)
    @limiter = Limiter.new
    directory = Spool.new(File.expand_path(spool))
    @sender = Sender.new(target, directory)
    directory.prepare
    @spool = directory
    true
  rescue SystemCallError => e
    warn "spin-out: off, the spool directory can't be used (#{e.class})"
    false
  end

  # Writes a report for deliver to send. True when it was written. Never raises.
  # route is the pattern, such as "/posts/:id". Don't pass the path: it can hold a secret.
  def self.capture(error, method: "", route: "", request_id: "")
    spool = @spool
    report = @report
    return false if spool.nil? || report.nil?

    wake
    # A visitor can send any word as the method, which would get around the limit.
    verb = method.to_s
    verb = "OTHER" unless verb.empty? || METHODS.include?(verb)
    return false unless @limiter.allow?("#{error.class} #{verb} #{route}")

    id = SecureRandom.hex(16)
    place = Report::Place.new(verb, route.to_s, request_id.to_s)
    written = spool.write(id, report.build(id, error, place, @limiter.dropped))
    written ? @limiter.reset_dropped : @limiter.drop
    written
  rescue StandardError
    false
  end

  # Reports an error the block raises, then raises it again. For jobs, streams and
  # server.every blocks, which Road's error block never sees:
  #
  #   SpinOut.watch("nightly report", except: [SpinJobs::RetryLater]) { ... }
  def self.watch(name, except: [])
    yield
  rescue StandardError => e
    capture(e, route: name) unless except.any? { |type| e.is_a?(type) }
    raise
  end

  # Sends what is waiting, and returns how many reports the server took. Never raises. It
  # blocks while it sends, so call it from server.every, not from a request.
  def self.deliver
    sender = @sender
    return 0 if @spool.nil? || sender.nil?

    sender.run
  rescue StandardError => e
    warn "spin-out: delivery failed (#{e.class})"
    0
  end

  # How many reports this process has dropped since it last wrote one.
  def self.dropped = @limiter.dropped

  # For Puma, which has no server.every: one thread in each process calls deliver. A forked
  # worker starts its own at its first error.
  def self.start(every: 5)
    raise NotImplementedError, "use server.every in a native build" if RUBY_ENGINE == "spinel"

    @interval = every
    wake
    nil
  end

  def self.wake
    return if RUBY_ENGINE == "spinel" || @interval.zero? || @thread&.alive?

    @thread = Thread.new do
      loop do
        deliver
        sleep @interval
      end
    end
  end
  private_class_method :wake
end
