# frozen_string_literal: true
# rbs_inline: enabled

require "json"

module Sigtap
  # The union of what every process of a run wrote: findings by method, kind,
  # parameter, and expected type, with the shapes that broke each one, and
  # what was watched and what was not.
  class Report
    Row = Data.define(
      :method,   #: String
      :kind,     #: String
      :name,     #: String?
      :expected, #: String
      :given,    #: Array[String]
      :count,    #: Integer
      :left,     #: Integer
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

    # A place a signature says `untyped`, and the shapes the calls of every process gave there.
    UntypedPlace = Data.define(
      :method, #: String
      :where,  #: String
      :given,  #: Array[String]
      :calls,  #: Integer
      :at,     #: String?
      :seen    #: Hash[String, [Integer, String?]] -- for each shape of given, its calls and the line of the first
    )

    # Why a method or a class of the signatures was not watched: the words
    # for one, the words for a count of one and of many, and a note.
    REASONS = {
      "c" => ["runs in C", "method runs in C", "methods run in C", " (attr_reader and its like, members of a Data or a Struct)"],
      "unnamed" => ["has a parameter with no name", "method has a parameter with no name", "methods have a parameter with no name", ""],
      "skipped" => ["is marked to skip", "method is marked to skip", "methods are marked to skip", ""],
      "unasked" => ["is not named by --only", "method is not named by --only", "methods are not named by --only", ""],
      "unloaded" => ["was not loaded", "class with signatures was not loaded", "classes with signatures were not loaded", ""],
      "elsewhere" => ["has no class body in the checked code", "class has no class body in the checked code",
                      "classes have no class body in the checked code", " (a class of a library or of Ruby that the signatures describe)"]
    }.freeze #: Hash[String, [String, String, String, String]]

    attr_reader :rows #: Array[Row]
    attr_reader :refused #: Array[Row]
    # Each hypothesis a run refuted: its name, the method, and what answers in its place.
    attr_reader :refuted #: Array[[String, String, String]]
    # Each write `--ivars` saw library code make that refutes a hypothesis:
    # its name, the class and variable, the library frame, and how many times.
    attr_reader :written #: Array[[String, String, String, Integer]]
    # Each write the hypothesis names as its own exception: the reason, then as above.
    attr_reader :modeled #: Array[[String, String, String, Integer]]
    attr_reader :troubles #: Array[[String, String]]
    attr_reader :narrows #: Array[Narrow]
    attr_reader :untyped #: Array[UntypedPlace]
    attr_reader :watched #: Array[String]
    attr_reader :unwatched #: Hash[String, String]
    attr_reader :released #: Array[String]
    attr_reader :counts #: Hash[String, Integer]
    attr_reader :called #: Hash[String, Integer]
    attr_reader :processes #: Integer

    # Each write with how many times the processes saw it, in order.
    #: (Hash[[String, String, String], Integer] seen) -> Array[[String, String, String, Integer]]
    def self.counted(seen)
      rows = seen.map do |(name, subject, by), count|
        row = [name, subject, by, count] #: [String, String, String, Integer]
        row
      end
      rows.sort
    end

    #: (Array[String] dirs) -> Report
    def self.read(dirs)
      rows = {} #: Hash[[String, String, String?, String], Hash[String, untyped]]
      troubles = {} #: Hash[[String, String], bool]
      counts = Hash.new(0) #: Hash[String, Integer]
      called = Hash.new(0) #: Hash[String, Integer]
      narrows = {} #: Hash[[String, String, String], Hash[String, untyped]]
      untyped = {} #: Hash[[String, String], Hash[String, untyped]]
      watched = {} #: Hash[String, bool]
      unwatched = {} #: Hash[String, String]
      released = [] #: Array[String]
      declared = [] #: Array[String]
      reached = [] #: Array[String]
      elsewhere = [] #: Array[String]
      blind = Hash.new(0) #: Hash[String, Integer]
      refuted = {} #: Hash[[String, String, String], bool]
      written = Hash.new(0) #: Hash[[String, String, String], Integer]
      modeled = Hash.new(0) #: Hash[[String, String, String], Integer]
      files = dirs.flat_map { |dir| Dir.glob("*.jsonl", base: dir).map { File.join(dir, _1) } }
      files.each do |file|
        File.foreach(file) do |line|
          entry = JSON.parse(line)
          if (f = entry["finding"])
            row = (rows[[f["method"], f["kind"], f["name"], f["expected"]]] ||= { "given" => [], "count" => 0, "left" => 0, "at" => f["at"], "from" => [], "entered" => [] })
            row["given"] |= f["given"]
            row["count"] += f["count"]
            row["left"] += f["left"].to_i
            row["from"] = (row["from"] | (f["from"] || [])).first(Ledger::SITES)
            row["entered"] = (row["entered"] | (f["entered"] || [])).first(Ledger::SITES)
          elsif (t = entry["trouble"])
            troubles[[t["subject"], t["message"]]] = true
          elsif (n = entry["narrow"])
            narrow = (narrows[[n["method"], n["where"], n["declared"]]] ||= { "unseen" => n["unseen"], "calls" => 0, "left" => 0, "at" => n["at"] })
            narrow["unseen"] &= n["unseen"]
            narrow["calls"] += n["calls"]
            narrow["left"] += n["left"].to_i
          elsif (y = entry["untyped"])
            place = (untyped[[y["method"], y["where"]]] ||= { "given" => [], "calls" => 0, "at" => y["at"], "seen" => {} })
            place["given"] |= y["given"]
            # A folder of an earlier sigtap has no `seen`.
            earlier = {} #: Hash[String, [Integer, String?]]
            place["seen"].merge!(y.fetch("seen", earlier)) { |_, one, other| [one[0] + other[0], one[1] || other[1]] }
            place["calls"] += y["calls"]
          elsif (w = entry["watched"])
            w.each { watched[_1] = true }
          elsif (u = entry["unwatched"])
            unwatched.merge!(u)
          elsif (r = entry["released"])
            released |= r
          elsif (k = entry["classes"])
            declared |= k["declared"]
            reached |= k["reached"]
            elsewhere |= k["elsewhere"] || []
          elsif (d = entry["called"])
            d.each { |name, n| called[name] += n }
          elsif (c = entry["counts"])
            c.each { |name, n| counts[name] += n }
          elsif (x = entry["refuted"])
            refuted[[x["hypothesis"], x["method"], x["answers"]]] = true
          elsif (w = entry["written"])
            written[[w["hypothesis"], w["subject"], w["by"]]] += w["count"]
          elsif (m = entry["modeled"])
            modeled[[m["reason"], m["subject"], m["by"]]] += m["count"]
          elsif (b = entry["blind"])
            blind[b] += 1
          end
        end
      end
      # A class one process never loaded is still another library's class when any process had it.
      (declared - reached).each { unwatched[_1] = elsewhere.include?(_1) ? "elsewhere" : "unloaded" }
      # A process that could not start watching is named by how many there were of it.
      sightless = blind.sort.map { |message, count| ["#{count} #{count == 1 ? "process" : "processes"}", message] } #: Array[[String, String]]
      # A value the signature rules out, given in calls that all ended in a
      # raise, is a value the code did not take: most often a test of that
      # refusal. A call that returned took the value, and that is a finding.
      refused, findings = rows.map { |(method, kind, name, expected), row|
        Row.new(method:, kind:, name:, expected:, given: row["given"].sort, count: row["count"], left: row["left"], at: row["at"], from: row["from"],
                entered: row["entered"])
      }.sort_by { [_1.method, _1.kind, _1.name.to_s, _1.expected] }.partition { _1.left == _1.count }
      new(
        rows: findings,
        refused: refused,
        troubles: troubles.keys.sort + sightless,
        narrows: narrows.reject { |_, narrow| narrow["unseen"].empty? }
          .map { |(method, where, declared_type), narrow|
            Narrow.new(method:, where:, declared: declared_type, unseen: narrow["unseen"], calls: narrow["calls"], left: narrow["left"], at: narrow["at"])
          }
          .sort_by { [-_1.calls, _1.method, _1.where] },
        untyped: untyped.map { |(method, where), place|
          given = Untyped.listed(place["given"])
          UntypedPlace.new(method:, where:, given:, calls: place["calls"], at: place["at"], seen: place["seen"].slice(*given))
        }.sort_by { [-_1.calls, _1.method, _1.where] },
        watched: watched.keys.sort,
        unwatched: unwatched.reject { |label, _| watched.key?(label) }.sort.to_h,
        released: released.sort,
        counts: counts,
        called: called,
        processes: files.size - blind.values.sum,
        refuted: refuted.keys.sort,
        written: counted(written),
        modeled: counted(modeled)
      )
    end

    #: (rows: Array[Row], refused: Array[Row], troubles: Array[[String, String]], narrows: Array[Narrow], untyped: Array[UntypedPlace], watched: Array[String], unwatched: Hash[String, String], released: Array[String], counts: Hash[String, Integer], processes: Integer, ?called: Hash[String, Integer], ?refuted: Array[[String, String, String]], ?written: Array[[String, String, String, Integer]], ?modeled: Array[[String, String, String, Integer]]) -> void
    def initialize(rows:, refused:, troubles:, narrows:, untyped:, watched:, unwatched:, released:, counts:, processes:, called: {}, refuted: [], written: [], modeled: [])
      @refuted = refuted
      @written = written
      @modeled = modeled
      @rows = rows
      @refused = refused
      @troubles = troubles
      @narrows = narrows
      @untyped = untyped
      @watched = watched
      @unwatched = unwatched
      @released = released
      @counts = counts
      @called = called
      @processes = processes
    end

    #: () -> bool
    def clean? = rows.empty? && troubles.empty? && refuted.empty? && written.empty?

    #: () -> String
    def to_text
      lines = rows.flat_map { finding_lines(_1) }
      lines += refused.flat_map { finding_lines(_1, "refused: ") }
      lines += refuted.map { |hypothesis, method, answers| "refuted: #{hypothesis}: #{method} is answered by #{answers}, not the def its signature was read from" }
      lines += written.map { |hypothesis, subject, by, count| "refuted: #{hypothesis}: #{subject} written by #{by} (#{times(count)})" }
      lines += modeled.map { |reason, subject, by, count| "modeled: #{reason}: #{subject} written by #{by} (#{times(count)})" }
      lines += troubles.map { |subject, message| "not watched: #{subject}: #{message}" }
      lines += narrows.map { narrow_line(_1) }
      lines += untyped.map { untyped_line(_1) }
      reasons = unwatched.values.tally
      REASONS.each do |why, (_, one, many, note)|
        count = reasons[why] or next
        lines << "not watched: #{count} #{count == 1 ? one : many}#{note}"
      end
      lines << summary
      lines.join("\n") + "\n"
    end

    # Every method by name: the ones that were watched, and the ones the
    # signatures describe that were not, each with its reason.
    #: () -> String
    def to_methods_text
      lines = watched.map { "#{released.include?(_1) ? "watched, then let go" : "watched"} (#{calls_seen(_1)}): #{_1}" }
      lines += troubles.map { |subject, message| "not watched: #{subject}: #{message}" }
      lines += unwatched.map { |label, why| "not watched: #{label}: #{REASONS.fetch(why).first}" }
      lines.join("\n") + "\n"
    end

    #: () -> String
    def to_json_lines
      entries = rows.map { { "finding" => _1.to_h.transform_keys(&:to_s) } } +
        refused.map { { "refused" => _1.to_h.transform_keys(&:to_s) } } +
        refuted.map { |hypothesis, method, answers| { "refuted" => { "hypothesis" => hypothesis, "method" => method, "answers" => answers } } } +
        written.map { |hypothesis, subject, by, count| { "written" => { "hypothesis" => hypothesis, "subject" => subject, "by" => by, "count" => count } } } +
        modeled.map { |reason, subject, by, count| { "modeled" => { "reason" => reason, "subject" => subject, "by" => by, "count" => count } } } +
        troubles.map { |subject, message| { "trouble" => { "subject" => subject, "message" => message } } } +
        narrows.map { { "narrow" => _1.to_h.transform_keys(&:to_s) } } +
        untyped.map { { "untyped" => _1.to_h.transform_keys(&:to_s) } } +
        unwatched.map { |label, why| { "not_watched" => { "name" => label, "why" => REASONS.fetch(why).first } } } +
        watched.map { { "watched" => { "name" => _1, "calls" => called.fetch(_1, 0), "let_go" => released.include?(_1) } } } +
        [{ "summary" => totals }]
      entries.map { JSON.generate(_1) }.join("\n") + "\n"
    end

    private

    #: (Integer count) -> String
    def times(count) = count == 1 ? "once" : "#{count} times"

    # A count of calls a watched method made, or that it made none: a type the
    # run vouches for only where a call reached it.
    #: (String label) -> String
    def calls_seen(label)
      n = called.fetch(label, 0)
      n.zero? ? "never called" : "#{n} #{n == 1 ? "call" : "calls"}"
    end

    # The same keys whatever the run did, so a reader need not ask whether one is there.
    #: () -> Hash[String, Integer]
    def totals
      { "findings" => rows.size, "refused" => refused.size, "processes" => processes, "classes" => classes, "methods" => watched.size, "not_watched" => unwatched.size,
        "calls" => counts["calls"], "shapes" => counts["shapes"], "checks" => counts["checks"], "released" => released.size }
    end

    # How many calls a line speaks of. Sampling may have let the method go,
    # and then the number stops there: a reader must not take it for all the
    # calls the run made.
    #: (String method, Integer calls, ?String more) -> String
    def calls_of(method, calls, more = "")
      "#{calls} #{calls == 1 ? "call" : "calls"}#{more}#{" before it was let go" if released.include?(method)}"
    end

    # Classes with a watched method. A module that only holds other classes is not one.
    #: () -> Integer
    def classes = watched.map { _1.sub(/[#.][^#.]*\z/, "") }.uniq.size

    # The break on one line, and under it where to look: the method, the
    # lines that called it, and the lines outside the checked code that led there.
    #: (Row row, ?String label) -> Array[String]
    def finding_lines(row, label = "")
      given = row.given.empty? ? "" : ", given #{row.given.join(", ")}"
      places = [] #: Array[String]
      places << "at #{row.at}" if row.at
      places << "called from #{row.from.join(", ")}" unless row.from.empty?
      places << "entered from #{row.entered.join(", ")}" unless row.entered.empty?
      left = if row.left.zero? then ""
             elsif row.left == row.count then ", none returned"
             else ", #{row.left} did not return"
             end
      head = "#{label}#{row.method}: #{[row.kind, row.name].compact.join(" ")} expected #{row.expected}#{given} (#{calls_of(row.method, row.count, left)})"
      places.empty? ? [head] : [head, "  #{places.join(", ")}"]
    end

    # Says what the calls did, and not what the code can do: a path no call
    # took may still give the type.
    #: (Narrow narrow) -> String
    def narrow_line(narrow)
      verb = narrow.where == "return" ? "returned" : "gave"
      left = narrow.left.positive? ? ", #{narrow.left} more did not return" : ""
      "narrow: #{narrow.method}: #{narrow.where} is #{narrow.declared}, no call #{verb} #{narrow.unseen.join(", ")} " \
        "(#{calls_of(narrow.method, narrow.calls, left)})#{" at #{narrow.at}" if narrow.at}"
    end

    #: (UntypedPlace place) -> String
    def untyped_line(place)
      verb = place.where == "return" ? "returned" : "gave"
      "untyped: #{place.method}: #{place.where}, calls #{verb} #{place.given.join(", ")} " \
        "(#{calls_of(place.method, place.calls)})#{" at #{place.at}" if place.at}"
    end

    #: () -> String
    def summary
      "#{rows.size} #{rows.size == 1 ? "finding" : "findings"}: " \
        "#{watched.size} #{watched.size == 1 ? "method" : "methods"} of #{classes} #{classes == 1 ? "class" : "classes"} watched " \
        "in #{processes} #{processes == 1 ? "process" : "processes"}, " \
        "#{seen}#{let_go}"
    end

    # Every call is seen, and a call is checked in full when its shape is new
    # for the method. "467 of 31,570 calls checked" read as a run that had
    # looked at little, so the line says calls and shapes. A shape that broke
    # a signature is checked again on each call, so the checks can be more
    # than the shapes, and the line counts the shapes.
    #: () -> String
    def seen
      calls = counts["calls"]
      shapes = counts["shapes"]
      text = "#{calls} #{calls == 1 ? "call" : "calls"}"
      return text if calls.zero?

      counts["checks"] == calls ? "#{text}, each checked" : "#{text} in #{shapes} #{shapes == 1 ? "shape" : "shapes"}"
    end

    # The number of calls counts no call of a method after sampling let it go,
    # so a report that let methods go says so beside it.
    #: () -> String
    def let_go
      return "" if released.empty?

      ", #{released.size} #{released.size == 1 ? "method" : "methods"} let go (later calls of #{released.size == 1 ? "it" : "them"} were not seen)"
    end
  end
end
