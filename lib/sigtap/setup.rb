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
    end

    #: () -> void
    def self.finish
      @ledger&.write(@tap&.narrowings || [])
    end

    @waiting = TracePoint.new(:end) do |tp|
      path = tp.path
      start(tp.self, path) if path && project_code?(File.expand_path(path)) && !from_gemspec?
    end

    # Registered now, before anything else of the process, so it runs after
    # every other `at_exit`: Minitest runs its tests in one.
    at_exit { finish }
    @waiting.enable
  end
end
