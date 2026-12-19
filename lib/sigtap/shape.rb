# frozen_string_literal: true
# rbs_inline: enabled

module Sigtap
  # The shape of a value: its class, and for a collection the classes of its
  # first few elements. A finding and a sample speak of shapes, never of
  # values, so a report holds nothing a production value could leak.
  module Shape
    CLASS_OF = Kernel.instance_method(:class) #: UnboundMethod
    NAME_OF = Module.instance_method(:name) #: UnboundMethod
    # Describing a mismatch must not call application overrides on
    # collections the checker may have stopped before reaching.
    ARRAY_FIRST = Array.instance_method(:first) #: UnboundMethod
    HASH_EACH = Hash.instance_method(:each_pair) #: UnboundMethod
    # Enough to tell `Array[String]` from `Array[Symbol]` and cheap on a long list.
    PEEK = 3
    # A parsed document nests without limit, and a list can hold itself.
    DEPTH = 2

    #: (untyped value, ?Integer depth) -> String
    def self.of(value, depth = DEPTH)
      case value
      when nil then "nil"
      when true, false then "bool"
      when Array
        return "Array" if depth.zero?

        elements = ARRAY_FIRST.bind_call(value, PEEK) #: Array[untyped]
        elements.empty? ? "Array" : "Array[#{union(elements, depth - 1)}]"
      when Hash
        return "Hash" if depth.zero?

        pairs = [] #: Array[[untyped, untyped]]
        HASH_EACH.bind_call(value) do |key, item|
          pairs << [key, item]
          break if pairs.size == PEEK
        end
        pairs.empty? ? "Hash" : "Hash[#{union(pairs.map(&:first), depth - 1)}, #{union(pairs.map(&:last), depth - 1)}]"
      else class_name(value)
      end
    end

    # What sampling tells two calls apart by. A signature often lists the
    # symbols it takes (`:asc | :desc`) or says `true`, and then two values
    # of one class differ in whether they keep it, so a Symbol and a boolean
    # stand for themselves. A program has few of them, where it has no end of
    # strings and numbers. This is kept in memory only: a report gets `of`.
    # Any other plain value stands for its class itself: the same split as
    # its name, without building a string on each call of a hot method.
    #: (untyped value) -> (String | Symbol | bool | Module | nil)
    def self.sampled(value)
      case value
      when Symbol, true, false, nil then value
      when Array, Hash then of(value)
      else CLASS_OF.bind_call(value)
      end
    end

    #: (Array[untyped] values, Integer depth) -> String
    def self.union(values, depth) = values.map { of(_1, depth) }.uniq.join(" | ")

    # BasicObject has no `class`, and an anonymous class has no name.
    #: (untyped value) -> String
    def self.class_name(value)
      klass = CLASS_OF.bind_call(value)
      NAME_OF.bind_call(klass) || "(anonymous class)"
    end
  end
end
