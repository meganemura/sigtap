# frozen_string_literal: true
# rbs_inline: enabled

require "rbs"

module Sigtap
  # Keeps, for each place a signature allows more than one type (`String?`,
  # `Integer | String`), which of those types real calls have not used yet.
  # A type that is never used after many calls is a reason to look at the
  # signature: it may allow more than the code needs.
  class Narrowing
    # One argument or the return value of a method. `index` is the place of
    # the argument among the method's parameters, and nil for the return value.
    Slot = Struct.new(
      :index,    #: Integer?
      :where,    #: String
      :declared, #: String
      :unseen    #: Array[untyped]
    )

    # `left` counts the calls that ended in a raise or a throw: they gave
    # arguments and returned nothing.
    Watch = Struct.new(
      :label, #: String
      :at,    #: String?
      :slots, #: Array[Slot]
      :calls, #: Integer
      :left   #: Integer
    )

    #: () -> void
    def initialize
      @watches = {} #: Hash[untyped, Watch]
      @pid = Process.pid #: Integer
    end

    # Takes a method whose signature has one overload, and says whether it has such a place.
    #: (untyped key, String label, String? at, Array[RBS::MethodType] method_types, Array[[Symbol, Symbol]] parameters) -> bool
    def add(key, label, at, method_types, parameters)
      return false unless method_types.size == 1

      function = method_types.first.type
      return false unless function.is_a?(RBS::Types::Function)

      slots = argument_slots(function, parameters)
      result = slot(nil, "return", function.return_type)
      slots << result if result
      @watches[key] = Watch.new(label:, at:, slots:, calls: 0, left: 0) unless slots.empty?
      !slots.empty?
    end

    # True while calls of the method can still tell something new.
    #: (untyped key) -> bool
    def pending?(key) = @watches[key]&.slots&.any? { !_1.unseen.empty? } || false

    # Takes one call. `early` says it ended in a raise or a throw. The block
    # says whether a value is of a type.
    #: (untyped key, Array[untyped] values, untyped result, bool early) { (untyped, untyped) -> boolish } -> void
    def see(key, values, result, early)
      watch = @watches[key] or return
      forget_calls unless @pid == Process.pid
      watch.calls += 1
      watch.left += 1 if early
      watch.slots.each do |slot|
        index = slot.index
        next if slot.unseen.empty? || (index.nil? && early)

        value = index ? values[index] : result
        slot.unseen.reject! { |type| yield(value, type) }
      end
    end

    # A row for each place of each method that was called, also where every
    # type was used: a type counts as not used only when no process used it.
    # A return value has a row only when a call returned.
    #: () -> Array[Hash[String, untyped]]
    def rows
      # A forked child that made no call of its own has not dropped its parent's counts yet.
      forget_calls unless @pid == Process.pid
      @watches.each_value.select { _1.calls.positive? }.flat_map do |watch|
        watch.slots.filter_map do |slot|
          calls = slot.index ? watch.calls : watch.calls - watch.left
          next if calls.zero?

          { "narrow" => { "method" => watch.label, "where" => slot.where, "declared" => slot.declared, "unseen" => slot.unseen.map(&:to_s),
                          "calls" => calls, "left" => slot.index ? 0 : watch.left, "at" => watch.at } }
        end
      end
    end

    private

    # A forked child starts with the calls its parent counted, and the parent writes those itself.
    #: () -> void
    def forget_calls
      @pid = Process.pid
      @watches.each_value do |watch|
        watch.calls = 0
        watch.left = 0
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
          when :rest then positionals.clear && nil
          end
        found = declared && slot(index, "argument #{local}", declared.type)
        slots << found if found
      end
      slots
    end

    #: (Integer? index, String where, untyped type) -> Slot?
    def slot(index, where, type)
      return nil unless type.is_a?(RBS::Types::Optional) || type.is_a?(RBS::Types::Union)

      Slot.new(index:, where:, declared: type.to_s, unseen: members(type).uniq)
    end

    # The types a value of the place can be of. A union inside an optional
    # (`(String | IO)?`) is each of its own types: as one type, it would
    # count as used by a String and never say that no call gave an IO.
    #: (untyped type) -> Array[untyped]
    def members(type)
      case type
      when RBS::Types::Optional then members(type.type) << RBS::Types::Bases::Nil.new(location: nil)
      when RBS::Types::Union then type.types.flat_map { members(_1) }
      else [type]
      end
    end
  end
end
