# frozen_string_literal: true
# rbs_inline: enabled

require "json"

module Sigtap
  # The union of what every process of a run wrote: findings by method, kind,
  # and expected type, with the shapes that broke each one.
  class Report
    Row = Data.define(
      :method,   #: String
      :kind,     #: String
      :expected, #: String
      :given,    #: Array[String]
      :count     #: Integer
    )

    # A type a signature allows that no call used, in any process.
    Narrow = Data.define(
      :method,   #: String
      :where,    #: String
      :declared, #: String
      :unseen,   #: Array[String]
      :calls     #: Integer
    )

    attr_reader :rows #: Array[Row]
    attr_reader :troubles #: Array[[String, String]]
    attr_reader :narrows #: Array[Narrow]
    attr_reader :counts #: Hash[String, Integer]
    attr_reader :processes #: Integer

    #: (String dir) -> Report
    def self.read(dir)
      rows = {} #: Hash[[String, String, String], { given: Array[String], count: Integer }]
      troubles = {} #: Hash[[String, String], bool]
      counts = Hash.new(0) #: Hash[String, Integer]
      narrows = {} #: Hash[[String, String, String], { unseen: Array[String], calls: Integer }]
      files = Dir[File.join(dir, "*.jsonl")]
      files.each do |file|
        File.foreach(file) do |line|
          entry = JSON.parse(line)
          if (f = entry["finding"])
            row = (rows[[f["method"], f["kind"], f["expected"]]] ||= { given: [], count: 0 })
            row[:given] |= f["given"]
            row[:count] += f["count"]
          elsif (t = entry["trouble"])
            troubles[[t["subject"], t["message"]]] = true
          elsif (n = entry["narrow"])
            narrow = (narrows[[n["method"], n["where"], n["declared"]]] ||= { unseen: n["unseen"], calls: 0 })
            narrow[:unseen] &= n["unseen"]
            narrow[:calls] += n["calls"]
          elsif (c = entry["counts"])
            c.each { |name, n| counts[name] += n }
          end
        end
      end
      new(
        rows: rows.map { |(method, kind, expected), row| Row.new(method:, kind:, expected:, given: row[:given].sort, count: row[:count]) }.sort_by { [_1.method, _1.kind, _1.expected] },
        troubles: troubles.keys.sort,
        narrows: narrows.reject { |_, narrow| narrow[:unseen].empty? }
          .map { |(method, where, declared), narrow| Narrow.new(method:, where:, declared:, unseen: narrow[:unseen], calls: narrow[:calls]) }
          .sort_by { [-_1.calls, _1.method, _1.where] },
        counts: counts,
        processes: files.size
      )
    end

    #: (rows: Array[Row], troubles: Array[[String, String]], narrows: Array[Narrow], counts: Hash[String, Integer], processes: Integer) -> void
    def initialize(rows:, troubles:, narrows:, counts:, processes:)
      @rows = rows
      @troubles = troubles
      @narrows = narrows
      @counts = counts
      @processes = processes
    end

    #: () -> bool
    def clean? = rows.empty? && troubles.empty?

    #: () -> String
    def to_text
      lines = rows.map do |row|
        given = row.given.empty? ? "" : ", given #{row.given.join(", ")}"
        "#{row.method}: #{row.kind} expected #{row.expected}#{given} (#{row.count} #{row.count == 1 ? "check" : "checks"})"
      end
      lines += troubles.map { |subject, message| "not watched: #{subject}: #{message}" }
      lines += narrows.map do |narrow|
        "narrow: #{narrow.method}: #{narrow.where} is #{narrow.declared}, never #{narrow.unseen.join(", ")} (#{narrow.calls} #{narrow.calls == 1 ? "call" : "calls"})"
      end
      lines << summary
      lines.join("\n") + "\n"
    end

    #: () -> String
    def to_json_lines
      entries = rows.map { { "finding" => _1.to_h.transform_keys(&:to_s) } } +
        troubles.map { |subject, message| { "trouble" => { "subject" => subject, "message" => message } } } +
        narrows.map { { "narrow" => _1.to_h.transform_keys(&:to_s) } } +
        [{ "summary" => { "findings" => rows.size, "processes" => processes }.merge(counts) }]
      entries.map { JSON.generate(_1) }.join("\n") + "\n"
    end

    private

    #: () -> String
    def summary
      "#{rows.size} #{rows.size == 1 ? "finding" : "findings"}: " \
        "#{counts["methods"]} methods of #{counts["classes"]} classes watched in #{processes} #{processes == 1 ? "process" : "processes"}, " \
        "#{counts["checks"]} of #{counts["calls"]} calls checked, #{counts["released"]} methods released"
    end
  end
end
