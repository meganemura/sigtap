# frozen_string_literal: true
# rbs_inline: enabled

require "optparse"
require "rbconfig"
require "tmpdir"
require "fileutils"
require "json"

module Sigtap
  # The `sigtap` command. `run` starts a command with watching on in every
  # Ruby process it starts and prints the report; `report` prints a folder a
  # run left.
  class CLI
    USAGE = <<~TEXT
      Usage: sigtap run [options] -- COMMAND...
             sigtap report DIR [--json] [--methods]
             sigtap diff BASE NEW [--json]

      run options:
    TEXT

    #: (Array[String] argv, ?out: IO | StringIO, ?err: IO | StringIO) -> Integer
    def self.run(argv, out: $stdout, err: $stderr) = new(out:, err:).run(argv)

    # @rbs @out: IO | StringIO
    # @rbs @err: IO | StringIO

    #: (out: IO | StringIO, err: IO | StringIO) -> void
    def initialize(out:, err:)
      @out = out
      @err = err
    end

    #: (Array[String] argv) -> Integer
    def run(argv)
      case argv.first
      when "run" then run_command(argv.drop(1))
      when "report" then report(argv.drop(1))
      when "diff" then diff(argv.drop(1))
      else
        @err.puts(run_options({}).help)
        2
      end
    end

    private

    #: (Hash[Symbol, untyped] options) -> OptionParser
    def run_options(options)
      OptionParser.new do |o|
        o.banner = USAGE
        o.on("--sample POLICY", "`shapes:N` (the default is `shapes:10000`), `shapes`, or `all`") { options[:sample] = _1 }
        o.on("--skip NAMES", "classes and methods to leave alone: Shop::Cart,Shop::Cart#add,Shop.build") { options[:skip] = _1 }
        o.on("--only NAMES", "watch only these classes and methods: Shop::Cart,Shop::Pricing.discount") { options[:only] = _1 }
        o.on("--dir DIR", "keep what each process wrote in DIR") { options[:dir] = _1 }
        o.on("--json", "print JSON lines") { options[:json] = true }
        o.on("--methods", "print every method by name, watched or not, in place of the report") { options[:methods] = true }
        o.on("--fail", "exit 1 when the command passed and there is a finding") { options[:fail] = true }
        o.on("--narrow", "also list the types a signature allows and no call used") { options[:narrow] = true }
        o.on("--untyped", "also list where a signature says untyped, with the shapes the calls gave there") { options[:untyped] = true }
        o.on("--ivars", "also refute where library code writes an instance variable the signatures type") { options[:ivars] = true }
      end
    end

    # The signatures are loaded here once, and each watched process reads
    # the plan made of them in place of the signature files.
    #: (Array[String] argv) -> Integer
    def run_command(argv)
      require_relative "signatures"
      options = {} #: Hash[Symbol, untyped]
      command = run_options(options).order(argv)
      command.shift if command.first == "--"
      if command.empty?
        @err.puts(run_options({}).help)
        return 2
      end
      Sampling.parse(options[:sample]) if options[:sample]

      dir = options[:dir] ? File.expand_path(options[:dir]) : Dir.mktmpdir("sigtap")
      plan = File.join(dir, Plan::FILE)
      if File.exist?(plan) || File.symlink?(plan) || !Dir.glob("*.jsonl", base: dir).empty?
        @err.puts "sigtap: --dir already contains a plan or JSON lines files. Choose a fresh directory."
        return 2
      end
      env = watching(dir, options)
      config = Config.from_env(env)
      env["SIGTAP_CHECKED"] = config.scope.checked.join(File::PATH_SEPARATOR)
      begin
        Plan.write(dir, Signatures.plan(config))
      rescue Errno::EEXIST
        @err.puts "sigtap: --dir is already in use. Choose a fresh directory."
        return 2
      end
      status = run_to_its_end(env, command)
      FileUtils.rm_f(plan)
      report = Report.read([dir])
      FileUtils.remove_entry(dir) unless options[:dir]
      print(report, options)
      status.zero? && options[:fail] && !report.clean? ? 1 : status
    rescue ArgumentError, OptionParser::ParseError => e
      @err.puts(e.message)
      2
    end

    # Runs the command and gives its exit status, 128 plus the signal when a
    # signal ended it. A TERM sent to sigtap goes on to the command: it is
    # sent to one process, and sigtap ending alone would leave the command
    # running with no one to print what it saw. An INT comes from a terminal,
    # which has sent it to the command as well, so sigtap only stays to
    # print the report.
    #: (Hash[String, String] env, Array[String] command) -> Integer
    def run_to_its_end(env, command)
      # Ruby loads command-line -r files before those in RUBYOPT. Register
      # first so the trace sees their class bodies and our at_exit runs after
      # theirs. Ruby requires the same setup path only once. Keep RUBYOPT for
      # child processes and never add Ruby options to another command.
      if (command.first == "ruby" || command.first == RbConfig.ruby) && command.any? { _1.start_with?("-r") }
        command = [command.fetch(0), setup_option, *command.drop(1)]
      end
      # @type var term: Signal::trap_command
      # @type var int: Signal::trap_command
      pid = spawn(env, *command)
      term = Signal.trap("TERM") { pass_on("TERM", pid) }
      int = Signal.trap("INT") { nil }
      _, status = Process.wait2(pid)
      status.exitstatus || 128 + status.termsig.to_i
    rescue SystemCallError => e
      @err.puts("sigtap: #{e.message}")
      127
    ensure
      Signal.trap("TERM", term) if term
      Signal.trap("INT", int) if int
    end

    # The command may have ended between the signal and here.
    #: (String signal, Integer pid) -> void
    def pass_on(signal, pid)
      Process.kill(signal, pid)
    rescue SystemCallError
      nil
    end

    # The setup file goes in by its path: a process of another bundle cannot
    # find the gem by name, and it must still start.
    #: () -> String
    def setup_option = "-r#{File.join(__dir__.to_s, "setup.rb")}"

    #: (String dir, Hash[Symbol, untyped] options) -> Hash[String, String]
    def watching(dir, options)
      env = {
        "SIGTAP_DIR" => dir,
        "SIGTAP_ROOT" => Dir.pwd,
        "RUBYOPT" => [ENV["RUBYOPT"], setup_option].compact.join(" ")
      }
      env["SIGTAP_SAMPLE"] = options[:sample] if options[:sample]
      env["SIGTAP_SKIP"] = options[:skip] if options[:skip]
      env["SIGTAP_ONLY"] = options[:only] if options[:only]
      env["SIGTAP_NARROW"] = "1" if options[:narrow]
      env["SIGTAP_UNTYPED"] = "1" if options[:untyped]
      env["SIGTAP_IVARS"] = "1" if options[:ivars]
      env
    end

    #: (Array[String] argv) -> Integer
    def report(argv)
      options = { json: !argv.delete("--json").nil?, methods: !argv.delete("--methods").nil? }
      dir = argv.first
      unless dir && File.directory?(dir)
        @err.puts(run_options({}).help)
        return 2
      end
      report = Report.read([dir])
      print(report, options)
      report.clean? ? 0 : 1
    end

    # The findings of NEW that BASE does not have, and the ones BASE had that
    # NEW does not, so a gate can ask a machine whether a change added a
    # break. Each side is a folder a run kept with --dir, or the lines
    # `--json` printed. A finding is the same when its method, the kind and
    # name of the place, and the type expected there are.
    #: (Array[String] argv) -> Integer
    def diff(argv)
      json = !argv.delete("--json").nil?
      base, new = argv
      unless base && new && File.exist?(base) && File.exist?(new)
        @err.puts(run_options({}).help)
        return 2
      end
      before = findings(base)
      after = findings(new)
      added = after.reject { |key, _| before.key?(key) }.values
      gone = before.reject { |key, _| after.key?(key) }.values
      if json
        @out.print((added.map { { "new" => _1 } } + gone.map { { "gone" => _1 } } + [{ "summary" => { "new" => added.size, "gone" => gone.size } }]).map { JSON.generate(_1) }.join("\n") + "\n")
      else
        added.each { @out.puts "new: #{finding_line(_1)}" }
        gone.each { @out.puts "gone: #{finding_line(_1)}" }
        @out.puts "#{added.size} new, #{gone.size} gone"
      end
      added.empty? ? 0 : 1
    end

    #: (String path) -> Hash[Array[untyped], Hash[String, untyped]]
    def findings(path)
      rows =
        if File.directory?(path)
          Report.read([path]).rows.map { _1.to_h.transform_keys(&:to_s) }
        else
          File.readlines(path).filter_map { JSON.parse(_1)["finding"] rescue nil }
        end
      rows.to_h { [_1.values_at("method", "kind", "name", "expected"), _1] }
    end

    #: (Hash[String, untyped] row) -> String
    def finding_line(row)
      given = Array(row["given"])
      "#{row["method"]}: #{[row["kind"], row["name"]].compact.join(" ")} expected #{row["expected"]}#{", given #{given.join(" | ")}" unless given.empty?}"
    end

    #: (Report report, Hash[Symbol, untyped] options) -> void
    def print(report, options)
      text =
        if options[:methods] then report.to_methods_text
        elsif options[:json] then report.to_json_lines
        else report.to_text
        end
      @out.print(text)
    end
  end
end
