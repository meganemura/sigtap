# frozen_string_literal: true
# rbs_inline: enabled

module Sigtap
  # What one watched process needs to know. It comes from the environment,
  # because the watched process is started by someone else's command, and from
  # the project's Steepfile.
  class Config
    # sigtap never watches itself: its ledger would be watched while it writes what it saw.
    OWN = File.join(File.expand_path("..", __dir__.to_s), "") #: String

    attr_reader :root #: String
    attr_reader :scope #: Steepfile::Scope
    attr_reader :skips #: Array[String]
    attr_reader :sample #: String
    attr_reader :dir #: String
    attr_reader :narrow #: bool

    #: (?Hash[String, String?] env) -> Config
    def self.from_env(env = ENV)
      root = File.expand_path(env["SIGTAP_ROOT"] || Dir.pwd)
      new(
        root: root,
        scope: Steepfile.read(root),
        skips: (env["SIGTAP_SKIP"] || "").split(",").map(&:strip).reject(&:empty?),
        sample: env["SIGTAP_SAMPLE"] || Sampling::DEFAULT,
        dir: File.expand_path(env["SIGTAP_DIR"] || ".sigtap", root),
        narrow: env["SIGTAP_NARROW"] == "1"
      )
    end

    #: (root: String, scope: Steepfile::Scope, skips: Array[String], sample: String, dir: String, narrow: bool) -> void
    def initialize(root:, scope:, skips:, sample:, dir:, narrow:)
      @root = root
      @scope = scope
      @skips = skips
      @sample = sample
      @dir = dir
      @narrow = narrow
      @checked = scope.checked.map { File.join(File.expand_path(_1, root), "") } #: Array[String]
    end

    #: () -> Array[String]
    def signature_dirs = scope.signatures.map { File.expand_path(_1, root) }

    # A class is watched when its body is in a folder Steep checks: the same
    # code the signatures are held to, and never a gem a stub describes.
    #: (String name, String? path) -> bool
    def watch_class?(name, path)
      return false if path.nil? || skips.include?(name)

      full = File.expand_path(path)
      @checked.any? { full.start_with?(_1) } && !full.start_with?(OWN)
    end
  end
end
