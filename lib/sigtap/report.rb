# frozen_string_literal: true
# rbs_inline: enabled

require "json"

module Sigtap
  # The union of what every process of a run wrote: findings by method, kind,
  # parameter, and expected type, with the shapes that broke each one.
  class Report
    Row = Data.define(
      :method,   #: String
      :kind,     #: String
      :name,     #: String?
      :expected, #: String
      :given,    #: Array[String]
      :count,    #: Integer
      :at,       #: String?
      :from,     #: Array[String]
      :entered   #: Array[String]
    )

    # A type a signature allows that no call used, in any process.
    Narrow = Data.define(
      :method,   #: String
      :where,    #: String
      :declared, #: String
      :unseen,   #: Array[String]
      :calls,    #: Integer
      :left,     #: Integer
      :at        #: String?
    )

    attr_reader :rows #: Array[Row]
    attr_reader :troubles #: Array[[String, String]]
    attr_reader :narrows #: Array[Narrow]
    attr_reader :counts #: Hash[String, Integer]
    attr_reader :processes #: Integer

    #: (String dir) -> Report
    def self.read(dir)
      rows = {} #: Hash[[String, String, String?, String], Hash[String, untyped]]
      troubles = {} #: Hash[[String, String], bool]
      counts = Hash.new(0) #: Hash[String, Integer]
      narrows = {} #: Hash[[String, String, String], Hash[String, untyped]]
      files = Dir[File.join(dir, "*.jsonl")]
      files.each do |file|
        File.foreach(file) do |line|
          entry = JSON.parse(line)
          if (f = entry["finding"])
            row = (rows[[f["method"], f["kind"], f["name"], f["expected"]]] ||= { "given" => [], "count" => 0, "at" => f["at"], "from" => [], "entered" => [] })
            row["given"] |= f["given"]
            row["count"] += f["count"]
            row["from"] = (row["from"] | (f["from"] || [])).first(Ledger::SITES)
            row["entered"] = (row["entered"] | (f["entered"] || [])).first(Ledger::SITES)
          elsif (t = entry["trouble"])
            troubles[[t["subject"], t["message"]]] = true
          elsif (n = entry["narrow"])
            narrow = (narrows[[n["method"], n["where"], n["declared"]]] ||= { "unseen" => n["unseen"], "calls" => 0, "left" => 0, "at" => n["at"] })
            narrow["unseen"] &= n["unseen"]
            narrow["calls"] += n["calls"]
            narrow["left"] += n["left"].to_i
          elsif (c = entry["counts"])
            c.each { |name, n| counts[name] += n }
          end
        end
      end
      new(
        rows: rows.map { |(method, kind, name, expected), row|
          Row.new(method:, kind:, name:, expected:, given: row["given"].sort, count: row["count"], at: row["at"], from: row["from"], entered: row["entered"])
        }.sort_by { [_1.method, _1.kind, _1.name.to_s, _1.expected] },
        troubles: troubles.keys.sort,
        narrows: narrows.reject { |_, narrow| narrow["unseen"].empty? }
          .map { |(method, where, declared), narrow|
            Narrow.new(method:, where:, declared:, unseen: narrow["unseen"], calls: narrow["calls"], left: narrow["left"], at: narrow["at"])
          }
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
      lines = rows.flat_map { finding_lines(_1) }
      lines += troubles.map { |subject, message| "not watched: #{subject}: #{message}" }
      lines += narrows.map { narrow_line(_1) }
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

    # The break on one line, and under it where to look: the method, the
    # lines that called it, and the lines outside the checked code that led there.
    #: (Row row) -> Array[String]
    def finding_lines(row)
      given = row.given.empty? ? "" : ", given #{row.given.join(", ")}"
      places = [] #: Array[String]
      places << "at #{row.at}" if row.at
      places << "called from #{row.from.join(", ")}" unless row.from.empty?
      places << "entered from #{row.entered.join(", ")}" unless row.entered.empty?
      head = "#{row.method}: #{[row.kind, row.name].compact.join(" ")} expected #{row.expected}#{given} (#{row.count} #{row.count == 1 ? "check" : "checks"})"
      places.empty? ? [head] : [head, "  #{places.join(", ")}"]
    end

    # Says what the calls did, and not what the code can do: a path no call
    # took may still give the type.
    #: (Narrow narrow) -> String
    def narrow_line(narrow)
      verb = narrow.where == "return" ? "returned" : "gave"
      left = narrow.left.positive? ? ", #{narrow.left} more did not return" : ""
      "narrow: #{narrow.method}: #{narrow.where} is #{narrow.declared}, no call #{verb} #{narrow.unseen.join(", ")} " \
        "(#{narrow.calls} #{narrow.calls == 1 ? "call" : "calls"}#{left})#{" at #{narrow.at}" if narrow.at}"
    end

    #: () -> String
    def summary
      "#{rows.size} #{rows.size == 1 ? "finding" : "findings"}: " \
        "#{counts["methods"]} methods of #{counts["classes"]} classes watched in #{processes} #{processes == 1 ? "process" : "processes"}, " \
        "#{counts["checks"]} of #{counts["calls"]} calls checked, #{counts["released"]} methods released"
    end
  end
end
