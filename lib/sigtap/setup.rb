# frozen_string_literal: true
# rbs_inline: enabled

# Loaded with `-r` into every Ruby process of a watched command. It requires
# nothing here: a process may still be on its way to `Bundler.setup`, and a
# gem loaded before that, even a default gem such as json, can clash with the
# version the bundle picks. Many processes of a command (`bundle`, `rake`)
# never load the project's code at all, and those pay nothing.
#
# The watching starts when the first class body under the project root ends.
module Sigtap
  # The wait for the first class body of the project.
  module Setup
    ROOT = File.join(File.expand_path(ENV["SIGTAP_ROOT"] || Dir.pwd), "") #: String

    # A folder matches what is under it, and a file, which a Steepfile may
    # name too, matches itself alone.
    CHECKED = ENV.fetch("SIGTAP_CHECKED", "").split(File::PATH_SEPARATOR).map do
      full = File.expand_path(_1, ROOT)
      File.file?(full) ? full : File.join(full, "")
    end #: Array[String]

    # @rbs self.@missed: bool
    # @rbs self.@waiting: TracePoint
    # @rbs self.@ledger: Ledger?
    # @rbs self.@tap: Tap?

    # sigtap's own files are never the project's code, also when the project
    # is sigtap: its ledger would be watched while it writes what it saw.
    #: (String path) -> bool
    def self.project_code?(path) = path.start_with?(ROOT) && !path.start_with?(File.join(__dir__.to_s, ""))

    # A gemspec loads `version.rb` while Bundler is still choosing versions.
    #: () -> bool
    def self.from_gemspec? = caller_locations.any? { _1.path&.end_with?(".gemspec") }

    # The class whose end started the watching has already ended, so it is
    # watched here; the trace the tap starts sees the classes after it.
    #: (Module klass, String path) -> void
    def self.start(klass, path)
      @waiting.disable
      require_relative "../sigtap"
      require_relative "tap"
      config = Config.from_env
      @ledger = ledger = Ledger.new(config.dir)
      @tap = tap = Tap.start(config, ledger)
      tap.class_ended(klass, path)
    rescue LoadError, StandardError => e
      warn "sigtap: not watching: #{e.class}: #{e.message}"
      @ledger = @tap = nil
      blind(e)
    end

    # A process that could not start watching says so in a file of its own.
    # Without it the report counts only the processes that did start, and a
    # run whose test process saw nothing reads as a run with no finding.
    # What failed may be the loading itself (a gem the process activated at
    # a version rbs cannot use), so nothing is required here either and the
    # row is written by hand.
    #: (Exception error) -> void
    def self.blind(error)
      # Match Ledger.describe even when an exception overrides message.
      # @type var detail: Object
      detail = error.message
      first = detail.to_s.encode(Encoding::UTF_8, invalid: :replace, undef: :replace).lines.first.to_s.strip
      missed("#{error.class}: #{first}"[0, 300].to_s)
    end

    #: (String message) -> void
    def self.missed(message)
      @missed = true
      dir = File.expand_path(ENV["SIGTAP_DIR"] || ".sigtap", ROOT)
      Dir.mkdir(dir) unless File.directory?(dir)
      text = message.gsub(/["\\]/) { "\\#{_1}" }.gsub(/[\u0000-\u001f]/) { format("\\u%04x", _1.ord) }
      File.write(File.join(dir, "#{Process.pid}-blind.jsonl"), %({"blind":"#{text}"}\n))
    rescue SystemCallError
      nil
    end

    # What the process saw is written when it ends, also when a signal ends
    # it. A second signal must not cut the writing short, so it waits.
    #: () -> void
    def self.finish
      Thread.handle_interrupt(Object => :never) do
        @ledger&.write(@tap&.rows || [])
        @waiting.disable
        unless @missed || CHECKED.empty?
          # A helper loaded before setup can defer a require or a call until
          # its own at_exit. Only during shutdown, notice the first such event
          # without starting a new tap or changing the order of exit handlers.
          TracePoint.new(:end, :call) do |tp|
            path = File.absolute_path(tp.path, ROOT)
            next unless project_code?(path) && CHECKED.any? { |entry| entry.end_with?("/") ? path.start_with?(entry) : path == entry }

            tp.disable
            missed("#{path.delete_prefix(ROOT)} ran after sigtap finished. Calls at exit may be missing.")
          end.enable
        end
      end
    end

    @waiting = TracePoint.new(:end) do |tp|
      path = tp.path
      start(tp.self, path) if project_code?(File.expand_path(path)) && !from_gemspec?
    end

    # A child started by a shell may have already run its command-line -r
    # files. Their class bodies have ended, and their exit handlers will run
    # after ours. Keep watching later classes but report the gap even if a
    # later class starts a ledger. Do not load the Steepfile in this process.
    #: () -> String?
    def self.preloaded
      return if CHECKED.empty?

      # Bundler reads the gemspec between loading bundler.rb and finishing
      # bundler/setup.rb. Ignore its requires (often the version constant),
      # keeping project files on either side of that interval.
      features = $LOADED_FEATURES
      setup = features.find { |file| file.end_with?("/bundler/setup.rb") }
      if setup
        first = features.index(setup.delete_suffix("/setup.rb") + ".rb")
        last = features.index(setup)
        features = features.take(first) + features.drop(last + 1) if first && last && first < last
      end
      features.find do |path|
        path.end_with?(".rb") && project_code?(path) && CHECKED.any? { |entry| entry.end_with?("/") ? path.start_with?(entry) : path == entry }
      end
    end

    @missed = false
    if (path = preloaded)
      missed("#{path.delete_prefix(ROOT)} loaded before sigtap. Calls made at exit or before setup may be missing.")
    end

    # Register before the program starts so later exit handlers, such as
    # the one Minitest uses to run its tests, run before we write the ledger.
    at_exit { finish }
    @waiting.enable
  end
end
