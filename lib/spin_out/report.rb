# frozen_string_literal: true

require "json"
require "time"

module SpinOut
  # Builds a Sentry event: https://develop.sentry.dev/sdk/foundations/envelopes/event-payloads/
  class Report
    FRAMES = 50 # Sentry keeps no more
    CAUSES = 5
    TEXT = 200
    MESSAGE = 1000
    FRAME = /\A(.+?)(?::(\d+))?(?::in [`'](.*)')?\z/ # a native frame can lack the line

    # Where the error happened: the HTTP method, the route pattern and the request id.
    Place = Struct.new(:verb, :route, :request_id) do
      def tags = { "method" => verb, "request_id" => request_id }.reject { |_name, value| value.empty? }
    end

    def initialize(release, environment, root, messages)
      @release = clip(release)
      @environment = clip(environment)
      @root = root
      @messages = messages
    end

    def build(id, error, place, dropped)
      event = {
        "event_id" => id,
        "timestamp" => Time.now.utc.iso8601,
        "platform" => "ruby",
        "level" => "error",
        "environment" => @environment,
        "sdk" => { "name" => "spin.ruby", "version" => VERSION },
        "tags" => place.tags.transform_values { |value| clip(value) },
        "exception" => { "values" => chain(error).map { |link| exception(link) } }
      }
      event["release"] = @release unless @release.empty?
      event["extra"] = { "reports_dropped" => dropped } if dropped.positive?
      add_route(event, error, place)
      JSON.generate(event)
    end

    # Oldest call first, as Sentry wants. A path outside the app is cut to its file name.
    def frames(backtrace) = backtrace.first(FRAMES).reverse.filter_map { |line| frame(line) }

    private

    def add_route(event, error, place)
      route = clip(place.route)
      return if route.empty?

      event["transaction"] = route
      # With no frames Sentry would put every error of a class in one group.
      event["fingerprint"] = [error.class.to_s, clip(place.verb), route] if lines(error).empty?
    end

    # The error and its causes, the first cause first.
    def chain(error)
      links = [error]
      while links.length < CAUSES && (cause = links.first.cause)
        links.unshift(cause)
      end
      links
    end

    def exception(error)
      value = { "type" => clip(error.class.to_s), "mechanism" => { "type" => "generic", "handled" => false } }
      value["value"] = clip(error.message, MESSAGE) if @messages
      frames = frames(lines(error))
      value["stacktrace"] = { "frames" => frames } unless frames.empty?
      value
    end

    def lines(error) = error.backtrace || []

    def frame(line)
      match = FRAME.match(line.scrub("?"))
      return nil if match.nil?

      path = local(match[1].to_s)
      frame = { "filename" => clip(path.empty? ? File.basename(match[1].to_s) : path), "function" => clip(match[3].to_s),
                "in_app" => !path.empty? && !path.start_with?("vendor/") }
      frame["lineno"] = match[2].to_i if match[2]
      frame
    end

    # The path inside the app, or "".
    def local(path)
      return "" if path.start_with?("<", "(")

      full = File.expand_path(path)
      full.start_with?(@root) ? full.delete_prefix(@root) : ""
    end

    def clip(text, limit = TEXT) = text.scrub("?")[0, limit].to_s
  end
end
