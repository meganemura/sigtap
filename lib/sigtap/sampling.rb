# frozen_string_literal: true
# rbs_inline: enabled

module Sigtap
  # Decides which calls of a method are worth a check. A check costs far more
  # than the call it checks, and most calls of a method repeat a shape the
  # method has already been checked with.
  module Sampling
    # Never lets a method go: which breaks a run reports must not depend on
    # the order its calls came in, and a test suite shuffles that order.
    DEFAULT = "shapes"

    # `again` is what the check of this shape found when the shape was new,
    # so a call that repeats a broken shape is counted with it.
    Verdict = Data.define(
      :check,   #: bool
      :release, #: bool
      :again    #: Array[Finding]
    )
    NONE = Array.new.freeze #: Array[Finding]
    CHECK = Verdict.new(check: true, release: false, again: NONE).freeze #: Verdict
    PASS = Verdict.new(check: false, release: false, again: NONE).freeze #: Verdict
    LAST_PASS = Verdict.new(check: false, release: true, again: NONE).freeze #: Verdict

    # `all` checks every call. `shapes` checks a call only when its shape is
    # new for the method. `shapes:N` also lets the method go after N calls in
    # a row with no new shape.
    #: (String text) -> (All | NewShapes)
    def self.parse(text)
      case text
      when "all" then All.new
      when /\Ashapes(?::(\d+))?\z/ then NewShapes.new(quiet: $1.to_i)
      else raise ArgumentError, "SIGTAP_SAMPLE is `all`, `shapes`, or `shapes:N`, not `#{text}`"
      end
    end

    class All
      #: (untyped key, untyped shape) -> Verdict
      def see(key, shape) = CHECK

      #: (untyped key, untyped shape, Array[Finding] findings) -> void
      def broke(key, shape, findings) = nil
    end

    class NewShapes
      # `quiet` of 0 never lets a method go.
      #: (quiet: Integer) -> void
      def initialize(quiet:)
        @quiet = quiet
        @seen = {} #: Hash[untyped, Hash[untyped, Verdict]]
        @run = Hash.new(0) #: Hash[untyped, Integer]
      end

      #: (untyped key, untyped shape) -> Verdict
      def see(key, shape)
        shapes = (@seen[key] ||= Hash.new)
        known = shapes[shape]
        unless known
          shapes[shape] = PASS
          @run[key] = 0
          return CHECK
        end
        return LAST_PASS if @quiet.positive? && (@run[key] += 1) == @quiet

        known
      end

      # Remembers what a new shape broke, for the calls that repeat it.
      #: (untyped key, untyped shape, Array[Finding] findings) -> void
      def broke(key, shape, findings)
        (@seen[key] ||= Hash.new)[shape] = Verdict.new(check: false, release: false, again: findings)
      end
    end
  end
end
