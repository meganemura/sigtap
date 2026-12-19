# frozen_string_literal: true
# rbs_inline: enabled

module Sigtap
  # What one watched process needs to know. It comes from the environment,
  # because the watched process is started by someone else's command, and from
  # the project's Steepfile.
  class Config
    # sigtap never watches itself: its ledger would be watched while it writes what it saw.
    OWN = File.join(File.expand_path("..", __dir__.to_s), "") #: String

    # @rbs!
    #   interface _Env
    #     def []: (String) -> String?
    #   end

    # @rbs @checked: Array[String]
    # @rbs @home: String

    attr_reader :root #: String
    attr_reader :scope #: Steepfile::Scope
    attr_reader :skips #: Array[String]
    # nil watches every method the signatures declare.
    attr_reader :only #: Array[String]?
    attr_reader :sample #: String
    attr_reader :dir #: String
    attr_reader :narrow #: bool
    attr_reader :untyped #: bool
    attr_reader :ivars #: bool

    #: (?_Env env) -> Config
    def self.from_env(env = ENV)
      root = File.expand_path(env["SIGTAP_ROOT"] || Dir.pwd)
      new(
        root: root,
        scope: Steepfile.read(root),
        skips: names(env["SIGTAP_SKIP"]) || [],
        only: names(env["SIGTAP_ONLY"]),
        sample: env["SIGTAP_SAMPLE"] || Sampling::DEFAULT,
        dir: File.expand_path(env["SIGTAP_DIR"] || ".sigtap", root),
        narrow: env["SIGTAP_NARROW"] == "1",
        untyped: env["SIGTAP_UNTYPED"] == "1",
        ivars: env["SIGTAP_IVARS"] == "1"
      )
    end

    #: (root: String, scope: Steepfile::Scope, skips: Array[String], only: Array[String]?, sample: String, dir: String, narrow: bool, untyped: bool, ?ivars: bool) -> void
    def initialize(root:, scope:, skips:, only:, sample:, dir:, narrow:, untyped:, ivars: false)
      @root = root
      @scope = scope
      @skips = skips
      @only = only
      @sample = sample
      @dir = dir
      @narrow = narrow
      @untyped = untyped
      @ivars = ivars
      # A folder matches what is under it, and a file, which a Steepfile may
      # name too, matches itself alone.
      @checked = scope.checked.map do
        full = File.expand_path(_1, root)
        File.file?(full) ? full : File.join(full, "")
      end #: Array[String]
      @home = File.join(root, "")
    end

    #: (String? text) -> Array[String]?
    def self.names(text) = text&.split(",")&.map(&:strip)&.reject(&:empty?)

    # Whether `only` names the class or one of its methods. A class nested in
    # it is a class of its own, and is asked only by its own name.
    #: (String name) -> bool
    def asked_class?(name)
      only = @only or return true
      only.any? { _1 == name || _1.start_with?("#{name}#", "#{name}.") }
    end

    # Whether `only` names the method, or its whole class.
    #: (String class_name, String label) -> bool
    def asked?(class_name, label)
      only = @only or return true
      only.include?(class_name) || only.include?(label)
    end

    #: () -> Array[String]
    def signature_dirs = scope.signatures.map { File.expand_path(_1, root) }

    # A class is watched when its body is in a folder Steep checks: the same
    # code the signatures are held to, and never a gem a stub describes.
    #: (String name, String? path) -> bool
    def watch_class?(name, path)
      return false if path.nil? || skips.include?(name) || !asked_class?(name)

      checked?(path)
    end

    #: (String path) -> bool
    def checked?(path)
      full = File.expand_path(path)
      @checked.any? { _1.end_with?("/") ? full.start_with?(_1) : full == _1 } && !full.start_with?(OWN)
    end

    # True for the project's files that Steep does not check: its tests, its scripts.
    #: (String path) -> bool
    def beside_checked?(path)
      full = File.expand_path(path)
      full.start_with?(@home) && !checked?(full)
    end

    # A file as a report names it: by its place in the project, or in its gem.
    # A report is read on another machine, where the full path means nothing.
    #: (String path) -> String
    def place(path)
      full = File.expand_path(path)
      if full.start_with?(@home) then full.delete_prefix(@home)
      elsif (cut = full.rindex("/gems/")) then full[(cut + 6)..].to_s
      else full
      end
    end
  end
end
