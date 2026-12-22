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
    # @rbs @dir: String
    # @rbs @lock: Thread::Mutex
    # @rbs @pid: Integer
    # @rbs @findings: Hash[[String, String, String?, String], { given: Hash[String, bool], count: Integer, left: Integer, at: String?, from: Array[String], entered: Array[String] }]
    # @rbs @troubles: Hash[[String, String], bool]
    # @rbs @counts: Hash[Symbol, Integer]
    # @rbs @watched: Hash[String, bool]
    # @rbs @unwatched: Hash[String, String]
    # @rbs @released: Hash[String, bool]
    # @rbs @called: Hash[String, Integer]

    #: (String dir) -> void
    def initialize(dir)
      @dir = dir
      @lock = Mutex.new
      reset
    end

    # How many lines a finding keeps of those that called the method.
    SITES = 3
    # How many calls of a finding are asked where they came from. Reading
    # the stack costs more than the check, and a method that breaks its
    # signature in a loop would pay for it on every turn.
    ASKED = 8

    # The block gives the line that made the call and the line outside the
    # checked code that led there. It is called for the first calls only.
    # `left` says the call ended in a raise or a throw: a report tells a
    # value the code took from one it did not.
    #: (Finding finding, ?bool left) { () -> [String?, String?] } -> void
    def add(finding, left = false)
      own do
        row = (@findings[[finding.method, finding.kind, finding.name, finding.expected]] ||= blank(finding.at))
        row[:given][finding.given] = true if finding.given
        row[:left] += 1 if left
        if (row[:count] += 1) <= ASKED
          from, entered = yield
          keep(row[:from], from)
          keep(row[:entered], entered)
        end
      end
    end

    # A class sigtap could not watch, or a check that broke. The watched
    # code runs on either way, and the report says what was not looked at.
    #: (String subject, Exception error) -> void
    def trouble(subject, error)
      troubled(subject, Ledger.describe(error))
    end

    # A trouble whose words were found elsewhere: in the plan, when the
    # signatures were loaded by `sigtap run`.
    #: (String subject, String message) -> void
    def troubled(subject, message)
      own { @troubles[[subject, message]] = true }
    end

    # An error as a report names it: its class and the first line of its message.
    #: (Exception error) -> String
    def self.describe(error)
      # An exception from the watched code can override message and return nil.
      # @type var detail: Object
      detail = error.message
      first = detail.to_s.encode(Encoding::UTF_8, invalid: :replace, undef: :replace).lines.first.to_s.strip
      "#{error.class}: #{first}"[0, 300].to_s
    end

    #: (Symbol what) -> void
    def count(what)
      own { @counts[what] += 1 }
    end

    # A call of a watched method, counted for the run and for the method, so
    # a report can say which watched methods a run never reached.
    #: (String label) -> void
    def called(label)
      own do
        @counts[:calls] += 1
        @called[label] += 1
      end
    end

    # A method that is watched, by the name a finding gives it.
    #: (String label) -> void
    def watched(label)
      own { @watched[label] = true }
    end

    # A method the signatures describe and sigtap does not look at, and why.
    #: (String label, String why) -> void
    def unwatched(label, why)
      own { @unwatched[label] = why }
    end

    # A watched method that sampling let go: its later calls are not seen.
    #: (String label) -> void
    def released(label)
      own { @released[label] = true }
    end

    # `more` is rows of another kind that the process has to say.
    #: (?Array[Hash[String, untyped]] more) -> void
    def write(more = [])
      rows = own do
        @findings.map do |(method, kind, name, expected), row|
          { "finding" => { "method" => method, "kind" => kind, "name" => name, "expected" => expected, "given" => row[:given].keys.sort,
                           "count" => row[:count], "left" => row[:left], "at" => row[:at], "from" => row[:from], "entered" => row[:entered] } }
        end +
          @troubles.keys.map { |subject, message| { "trouble" => { "subject" => subject, "message" => message } } } +
          more + [{ "watched" => @watched.keys }, { "unwatched" => @unwatched }, { "released" => @released.keys }, { "called" => @called },
                  { "counts" => @counts.transform_keys(&:to_s) }]
      end
      FileUtils.mkdir_p(@dir)
      File.write(File.join(@dir, "#{$$}-#{SecureRandom.hex(4)}.jsonl"), rows.map { JSON.generate(_1) }.join("\n") + "\n")
    end

    private

    #: (String? at) -> { given: Hash[String, bool], count: Integer, left: Integer, at: String?, from: Array[String], entered: Array[String] }
    def blank(at)
      given = {} #: Hash[String, bool]
      from = [] #: Array[String]
      entered = [] #: Array[String]
      { given:, count: 0, left: 0, at:, from:, entered: }
    end

    #: (Array[String] sites, String? site) -> void
    def keep(sites, site)
      sites << site if site && sites.size < SITES && !sites.include?(site)
    end

    #: () -> void
    def reset
      @pid = $$
      @findings = {} #: Hash[[String, String, String?, String], { given: Hash[String, bool], count: Integer, left: Integer, at: String?, from: Array[String], entered: Array[String] }]
      @troubles = {} #: Hash[[String, String], bool]
      @counts = Hash.new(0) #: Hash[Symbol, Integer]
      @watched = {} #: Hash[String, bool]
      @unwatched = {} #: Hash[String, String]
      @released = {} #: Hash[String, bool]
      @called = Hash.new(0) #: Hash[String, Integer]
    end

    # A forked child starts with its parent's rows, which the parent writes
    # itself; the child drops them so the union counts each call once.
    # The process is asked as `$$`: a test of fork handling stubs `Process.pid`,
    # and the parent would then drop its own rows.
    #: [T] () { () -> T } -> T
    def own
      @lock.synchronize do
        reset unless @pid == $$
        yield
      end
    end
  end
end
