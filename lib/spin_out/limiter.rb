# frozen_string_literal: true

module SpinOut
  # At most PER_MINUTE reports a minute of the same error, in each process.
  class Limiter
    PER_MINUTE = 5
    KINDS = 200 # different errors counted in a minute; more share one count

    attr_reader :dropped

    def initialize
      @lock = Mutex.new
      @started = 0
      @counts = {}
      @dropped = 0
    end

    def allow?(kind, now = Process.clock_gettime(Process::CLOCK_MONOTONIC).to_i) = @lock.synchronize { count(kind, now) }

    def drop = @lock.synchronize { @dropped += 1 }

    def reset_dropped = @lock.synchronize { @dropped = 0 }

    private

    def count(kind, now)
      if @counts.empty? || now - @started >= 60
        @started = now
        @counts = {}
      end
      kind = "" unless @counts.key?(kind) || @counts.length < KINDS
      seen = @counts.fetch(kind, 0)
      if seen >= PER_MINUTE
        @dropped += 1
        return false
      end
      @counts[kind] = seen + 1
      true
    end
  end
end
