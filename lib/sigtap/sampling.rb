# frozen_string_literal: true
# rbs_inline: enabled

module Sigtap
  # Decides which calls of a method are worth a check. A check costs far more
  # than the call it checks, and most calls of a method repeat a shape the
  # method has already been checked with.
  module Sampling
    DEFAULT = "shapes:100"

    Verdict = Data.define(
      :check,  #: bool
      :release #: bool
    )
    CHECK = Verdict.new(check: true, release: false).freeze #: Verdict
    PASS = Verdict.new(check: false, release: false).freeze #: Verdict
    LAST_PASS = Verdict.new(check: false, release: true).freeze #: Verdict

    # `all` checks every call. `shapes:N` checks a call only when its shape is
    # new for the method, and lets the method go after N calls in a row with
    # no new shape; `shapes:0` never lets go.
    #: (String text) -> (All | NewShapes)
    def self.parse(text)
      case text
      when "all" then All.new
      when /\Ashapes(?::(\d+))?\z/ then NewShapes.new(quiet: ($1 || 100).to_i)
      else raise ArgumentError, "SIGTAP_SAMPLE is `all` or `shapes:N`, not `#{text}`"
      end
    end

    class All
      #: (untyped key, untyped shape) -> Verdict
      def see(key, shape) = CHECK
    end

    class NewShapes
      #: (quiet: Integer) -> void
      def initialize(quiet:)
        @quiet = quiet
        @seen = {} #: Hash[untyped, Hash[untyped, bool]]
        @run = Hash.new(0) #: Hash[untyped, Integer]
      end

      #: (untyped key, untyped shape) -> Verdict
      def see(key, shape)
        shapes = (@seen[key] ||= Hash.new)
        unless shapes.key?(shape)
          shapes[shape] = true
          @run[key] = 0
          return CHECK
        end
        (@run[key] += 1) == @quiet ? LAST_PASS : PASS
      end
    end
  end
end
