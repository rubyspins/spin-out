# frozen_string_literal: true

require "json"
require "net/http"
require "openssl"
require "time"

module SpinOut
  # Posts waiting reports. One that can't reach the server, or gets a 429, stays for the
  # next round. Any other answer ends it: Sentry asks clients not to resend.
  class Sender
    TIMEOUT = 5 # to connect, and again to answer
    ROUND = 5   # no new report is started after this many seconds
    ANSWER = 64 * 1024 # bytes of an answer's body read at most
    PAUSE = 60
    LONGEST_PAUSE = 86_400
    CLIENT = "spin-out/#{VERSION}".freeze

    # The server's answer. pause is how many seconds it wants to be left alone.
    Answer = Struct.new(:status, :pause) do
      def taken? = status >= 200 && status < 300
    end

    def initialize(dsn, spool)
      @dsn = dsn
      @spool = spool
    end

    # How many reports the server took.
    def run
      sent = 0
      @spool.exclusively { sent = round unless @spool.paused? }
      sent
    end

    # Seconds to wait before sending again: Retry-After, or the error limit in
    # X-Sentry-Rate-Limits ("60:error;default:organization, ..."), whichever is longer.
    def self.pause_for(status, retry_after, limits)
      pause = retry_after.to_i
      limits.split(",").each do |limit|
        seconds, categories = limit.strip.split(":")
        names = categories.to_s.split(";")
        pause = [pause, seconds.to_i].max if names.empty? || names.include?("error")
      end
      pause = PAUSE if status == 429 && pause < 1
      pause.clamp(0, LONGEST_PAUSE)
    end

    private

    def round
      sent = 0
      stop = clock + ROUND
      @spool.waiting.each do |name|
        break if clock > stop

        answer = attempt(name)
        sent += 1 if answer.taken?
        next unless answer.pause.positive?

        @spool.pause(answer.pause)
        break
      end
      sent
    end

    def attempt(name)
      body = @spool.read(name)
      if body.empty?
        @spool.delete(name)
        return Answer.new(0, 0)
      end
      answer = post(envelope(@spool.id(name), body))
      warn "spin-out: the server answered #{answer.status}" unless answer.taken?
      @spool.delete(name) unless answer.status == 429
      answer
    rescue Net::ReadTimeout
      # The server may have it already.
      @spool.delete(name)
      failed("Net::ReadTimeout")
    rescue StandardError => e
      failed(e.class.to_s)
    end

    def failed(reason)
      warn "spin-out: can't reach the server (#{reason}); trying again in #{PAUSE} s"
      Answer.new(0, PAUSE)
    end

    def envelope(id, body)
      head = JSON.generate({ "event_id" => id, "sent_at" => Time.now.utc.iso8601 })
      item = JSON.generate({ "type" => "event", "length" => body.bytesize, "content_type" => "application/json" })
      "#{head}\n#{item}\n#{body}\n"
    end

    def post(body)
      request = Net::HTTP::Post.new(@dsn.uri.request_uri)
      request["content-type"] = "application/x-sentry-envelope"
      request["user-agent"] = CLIENT
      request["x-sentry-auth"] = "Sentry sentry_version=7, sentry_client=#{CLIENT}, sentry_key=#{@dsn.key}"
      request.body = body
      answer = Answer.new(0, 0)
      connection.start do |http|
        http.request(request) { |response| answer = answer_of(response) }
      end
      answer
    end

    def connection
      http = Net::HTTP.new(@dsn.uri.host, @dsn.uri.port)
      http.use_ssl = @dsn.uri.scheme == "https"
      http.open_timeout = TIMEOUT
      http.read_timeout = TIMEOUT
      http.write_timeout = TIMEOUT
      http.max_retries = 0
      http
    end

    # The body is read in chunks and dropped. One that is too long or too slow is a timeout.
    def answer_of(response)
      size = 0
      stop = clock + TIMEOUT
      response.read_body do |chunk|
        size += chunk.bytesize
        raise Net::ReadTimeout if size > ANSWER || clock > stop
      end
      status = response.code.to_i
      Answer.new(status, Sender.pause_for(status, response["retry-after"].to_s, response["x-sentry-rate-limits"].to_s))
    end

    def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end
end
