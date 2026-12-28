# frozen_string_literal: true

require "fileutils"
require "securerandom"

module SpinOut
  # Reports waiting on disk, one file each, named TIME-ID.event so they sort by age.
  class Spool
    FILES = 100
    BYTES = 256 * 1024
    MAX_AGE = 3600
    NAME = /\A(\d{10})-(\h{32})\.(event|new)\z/

    def initialize(path) = @path = path

    def prepare
      FileUtils.mkdir_p(@path)
      File.chmod(0o700, @path)
    end

    # False when the spool is full, the report too big, or the disk refuses it.
    def write(id, body)
      return false if body.bytesize > BYTES || Dir.children(@path).length >= FILES

      file = File.join(@path, "#{Time.now.to_i}-#{id}")
      begin
        File.open("#{file}.new", File::WRONLY | File::CREAT | File::EXCL, 0o600) { |out| out.write(body) }
        File.rename("#{file}.new", "#{file}.event")
        true
      rescue SystemCallError, IOError
        FileUtils.rm_f("#{file}.new")
        false
      end
    end

    # Runs the block unless another process is in it. The lock goes with its process. It is
    # released by hand, because a process forked meanwhile has the file open too.
    def exclusively
      File.open(File.join(@path, "lock"), File::RDWR | File::CREAT, 0o600) do |lock|
        next unless lock.flock(File::LOCK_EX | File::LOCK_NB)

        begin
          yield
        ensure
          lock.flock(File::LOCK_UN)
        end
      end
    end

    # Names of the reports to send, oldest first. Deletes the expired and the half-written.
    def waiting(now = Time.now.to_i)
      Dir.children(@path).grep(NAME).sort.filter_map do |name|
        half = name.end_with?(".new")
        age = now - name.to_i
        if age > MAX_AGE || (half && age > 60)
          delete(name)
          next
        end
        name unless half
      end
    end

    def id(name) = name[NAME, 2].to_s

    # The report, or "" when the file is not one we finished writing.
    def read(name)
      file = File.join(@path, name)
      return "" if File.size(file) > BYTES

      body = File.read(file)
      body.start_with?("{\"event_id\":\"#{id(name)}\"") && body.end_with?("}") ? body : ""
    end

    def delete(name) = FileUtils.rm_f(File.join(@path, name))

    # Kept on disk, so that a restart obeys the server too.
    def pause(seconds, now = Time.now.to_i) = File.write(File.join(@path, "pause"), (now + seconds).to_s)

    def paused?(now = Time.now.to_i)
      file = File.join(@path, "pause")
      File.exist?(file) && File.read(file).to_i > now
    end
  end
end
