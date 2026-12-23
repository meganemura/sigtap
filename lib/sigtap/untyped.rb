# frozen_string_literal: true
# rbs_inline: enabled

require "rbs"

module Sigtap
  # Keeps, for each place a signature says `untyped` (an argument or the
  # return value), the shapes real calls gave there. The checker accepts
  # anything at such a place, so a report says nothing of it unless this
  # lists what came: the evidence for writing a real type.
  class Untyped
    # How many shapes a place keeps in one process, and in a report. A place
    # that takes many shapes is told by the mark after them, and more names
    # would only make the line long.
    KEEP = 6
    MORE = "..."

    # One argument or the return value of a method. `index` is the place of
    # the argument among the method's parameters, and nil for the return value.
    # `given` holds, for each shape, how many calls gave it and the line of the
    # first of them, so a reader can look at the call before writing a type.
    Slot = Struct.new(
      :index, #: Integer?
      :where, #: String
      :given, #: Hash[String, [Integer, String?]]
      :more,  #: bool
      :calls  #: Integer
    )

    Watch = Struct.new(
      :label, #: String
      :at,    #: String?
      :slots  #: Array[Slot]
    )

    # The shapes as a line shows them: sorted, at most KEEP, and MORE after
    # them when there were more. `shapes` may hold MORE already.
    #: (Array[String] shapes) -> Array[String]
    def self.listed(shapes)
      more = shapes.include?(MORE)
      sorted = (shapes - [MORE]).sort
      more || sorted.size > KEEP ? sorted.first(KEEP) << MORE : sorted
    end

    # @rbs @watches: Hash[untyped, Watch]
    # @rbs @pid: Integer

    #: () -> void
    def initialize
      @watches = {} #: Hash[untyped, Watch]
      @pid = $$
    end

    # Takes a method whose signature has one overload, and says whether it has such a place.
    #: (untyped key, String label, String? at, Array[RBS::MethodType] method_types, Array[[Symbol, Symbol]] parameters) -> bool
    def add(key, label, at, method_types, parameters)
      return false unless method_types.size == 1

      function = method_types.first.type
      return false unless function.is_a?(RBS::Types::Function)

      slots = argument_slots(function, parameters)
      slots << slot(nil, "return") if untyped?(function.return_type)
      @watches[key] = Watch.new(label:, at:, slots:) unless slots.empty?
      !slots.empty?
    end

    # Takes the shapes of one call, the ones sampling already took.
    # `returned` is nil when the call ended in a raise or a throw. The block
    # gives the line of the call, and runs only for a shape that is new here,
    # since it reads the stack.
    #: (untyped key, Array[String] given, String? returned) { () -> String? } -> void
    def see(key, given, returned)
      watch = @watches[key] or return
      forget_calls unless @pid == $$
      watch.slots.each do |slot|
        index = slot.index
        shape = index ? given[index] : returned
        next unless shape

        slot.calls += 1
        if (seen = slot.given[shape]) then seen[0] += 1
        elsif slot.given.size < KEEP then slot.given[shape] = [1, yield]
        else slot.more = true
        end
      end
    end

    # A row for each place that a call reached.
    #: () -> Array[Hash[String, untyped]]
    def rows
      forget_calls unless @pid == $$
      @watches.each_value.flat_map do |watch|
        watch.slots.filter_map do |slot|
          next if slot.calls.zero?

          given = Untyped.listed(slot.more ? slot.given.keys << MORE : slot.given.keys)
          { "untyped" => { "method" => watch.label, "where" => slot.where, "given" => given, "calls" => slot.calls, "at" => watch.at, "seen" => slot.given.dup } }
        end
      end
    end

    private

    # A forked child starts with the calls its parent saw, and the parent writes those itself.
    #: () -> void
    def forget_calls
      @pid = $$
      @watches.each_value do |watch|
        watch.slots.each do |slot|
          slot.given.clear
          slot.more = false
          slot.calls = 0
        end
      end
    end

    #: (RBS::Types::Function function, Array[[Symbol, Symbol]] parameters) -> Array[Slot]
    def argument_slots(function, parameters)
      positionals = function.required_positionals + function.optional_positionals
      keywords = function.required_keywords.merge(function.optional_keywords)
      slots = [] #: Array[Slot]
      parameters.each_with_index do |(kind, local), index|
        declared =
          case kind
          when :req, :opt then positionals.shift
          when :keyreq, :key then keywords[local]
          # After a rest parameter, a place in the method is no longer a place in the signature.
          when :rest
            positionals.clear
            nil
          end
        slots << slot(index, "argument #{local}") if declared && untyped?(declared.type)
      end
      slots
    end

    # Only `untyped` itself: inside another type (`Array[untyped]`,
    # `untyped?`), the type around it already says something.
    #: (untyped type) -> bool
    def untyped?(type) = type.is_a?(RBS::Types::Bases::Any)

    #: (Integer? index, String where) -> Slot
    def slot(index, where) = Slot.new(index:, where:, given: {}, more: false, calls: 0)
  end
end
