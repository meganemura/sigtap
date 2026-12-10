# frozen_string_literal: true
# rbs_inline: enabled

require "json"
require "fileutils"
require "securerandom"

module Sigtap
  # What one process saw. It is written when the process ends, one file per
  # process, so processes never share a file and a report is the union of the
  # files in a folder.
  class Ledger
    #: (String dir) -> void
    def initialize(dir)
      @dir = dir
      @lock = Mutex.new
      reset
    end

    #: (Finding finding) -> void
    def add(finding)
      own do
        row = (@findings[[finding.method, finding.kind, finding.expected]] ||= { given: Hash.new, count: 0 })
        row[:given][finding.given] = true if finding.given
        row[:count] += 1
      end
    end

    # A class sigtap could not watch, or a check that broke. The watched
    # code runs on either way, and the report says what was not looked at.
    #: (String subject, Exception error) -> void
    def trouble(subject, error)
      own { @troubles[[subject, "#{error.class}: #{error.message.to_s.lines.first.to_s.strip}"[0, 300]]] = true }
    end

    #: (Symbol what) -> void
    def count(what)
      own { @counts[what] += 1 }
    end

    # `more` is rows of another kind that the process has to say.
    #: (?Array[Hash[String, untyped]] more) -> void
    def write(more = [])
      rows = own do
        @findings.map { |(method, kind, expected), row| { "finding" => { "method" => method, "kind" => kind, "expected" => expected, "given" => row[:given].keys.sort, "count" => row[:count] } } } +
          @troubles.keys.map { |subject, message| { "trouble" => { "subject" => subject, "message" => message } } } +
          more + [{ "counts" => @counts.transform_keys(&:to_s) }]
      end
      FileUtils.mkdir_p(@dir)
      File.write(File.join(@dir, "#{Process.pid}-#{SecureRandom.hex(4)}.jsonl"), rows.map { JSON.generate(_1) }.join("\n") + "\n")
    end

    private

    #: () -> void
    def reset
      @pid = Process.pid
      @findings = {} #: Hash[[String, String, String], { given: Hash[String, bool], count: Integer }]
      @troubles = {} #: Hash[[String, String], bool]
      @counts = Hash.new(0) #: Hash[Symbol, Integer]
    end

    # A forked child starts with its parent's rows, which the parent writes
    # itself; the child drops them so the union counts each call once.
    #: [T] () { () -> T } -> T
    def own
      @lock.synchronize do
        reset unless @pid == Process.pid
        yield
      end
    end
  end
end
