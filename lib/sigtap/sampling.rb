# frozen_string_literal: true
# rbs_inline: enabled

module Sigtap
  # Decides which calls of a method are worth a check. A check costs far more
  # than the call it checks, and most calls of a method repeat a shape the
  # method has already been checked with.
  module Sampling
    # A method is let go only after many calls in a row that told nothing
    # new. With a small number, which breaks a run reported depended on the
    # order of its calls, and a test suite shuffles that order. With none, a
    # suite that calls one method a hundred million times took seven times
    # as long as it does unwatched.
    DEFAULT = "shapes:10000"

    # `fresh` says the shape is new for the method, which is what a report counts as a shape.
    Verdict = Data.define(
      :check,   #: bool
      :release, #: bool
      :fresh    #: bool
    )
    NEW = Verdict.new(check: true, release: false, fresh: true).freeze #: Verdict
    AGAIN = Verdict.new(check: true, release: false, fresh: false).freeze #: Verdict
    LAST_AGAIN = Verdict.new(check: true, release: true, fresh: false).freeze #: Verdict
    PASS = Verdict.new(check: false, release: false, fresh: false).freeze #: Verdict
    LAST_PASS = Verdict.new(check: false, release: true, fresh: false).freeze #: Verdict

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
      def see(key, shape) = AGAIN

      #: (untyped key, untyped shape) -> void
      def broke(key, shape) = nil
    end

    class NewShapes
      # @rbs @quiet: Integer
      # @rbs @seen: Hash[untyped, Hash[untyped, bool]]
      # @rbs @run: Hash[untyped, Integer]

      # `quiet` of 0 never lets a method go.
      #: (quiet: Integer) -> void
      def initialize(quiet:)
        @quiet = quiet
        # A method is one key object for the whole run, so it is found by
        # identity, without hashing the array it is on every call.
        seen = {} #: Hash[untyped, Hash[untyped, bool]]
        @seen = seen.compare_by_identity
        @run = Hash.new(0).compare_by_identity #: Hash[untyped, Integer]
      end

      #: (untyped key, untyped shape) -> Verdict
      def see(key, shape)
        shapes = (@seen[key] ||= Hash.new)
        unless shapes.key?(shape)
          shapes[shape] = false
          @run[key] = 0
          return NEW
        end
        last = @quiet.positive? && (@run[key] += 1) == @quiet
        if shapes[shape]
          last ? LAST_AGAIN : AGAIN
        else
          last ? LAST_PASS : PASS
        end
      end

      # A shape that broke a signature is checked on every call from then on.
      # A shape is classes, and a type can tell two values of one class apart
      # (`:asc | :desc`), so a call that repeats the shape may keep the
      # signature: only its own check says whether it counts.
      #: (untyped key, untyped shape) -> void
      def broke(key, shape)
        (@seen[key] ||= Hash.new)[shape] = true
      end
    end
  end
end
