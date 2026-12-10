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

    attr_reader :rows #: Array[Row]
    attr_reader :troubles #: Array[[String, String]]
    attr_reader :counts #: Hash[String, Integer]
    attr_reader :processes #: Integer

    #: (String dir) -> Report
    def self.read(dir)
      rows = {} #: Hash[[String, String, String], { given: Array[String], count: Integer }]
      troubles = {} #: Hash[[String, String], bool]
      counts = Hash.new(0) #: Hash[String, Integer]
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
          elsif (c = entry["counts"])
            c.each { |name, n| counts[name] += n }
          end
        end
      end
      new(
        rows: rows.map { |(method, kind, expected), row| Row.new(method:, kind:, expected:, given: row[:given].sort, count: row[:count]) }.sort_by { [_1.method, _1.kind, _1.expected] },
        troubles: troubles.keys.sort,
        counts: counts,
        processes: files.size
      )
    end

    #: (rows: Array[Row], troubles: Array[[String, String]], counts: Hash[String, Integer], processes: Integer) -> void
    def initialize(rows:, troubles:, counts:, processes:)
      @rows = rows
      @troubles = troubles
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
      lines << summary
      lines.join("\n") + "\n"
    end

    #: () -> String
    def to_json_lines
      entries = rows.map { { "finding" => _1.to_h.transform_keys(&:to_s) } } +
        troubles.map { |subject, message| { "trouble" => { "subject" => subject, "message" => message } } } +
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
