# frozen_string_literal: true
# rbs_inline: enabled

require "prism"

module Sigtap
  # Says which optional parameters of a method can take nil from their own
  # default. A trace sees a parameter's value after the defaults are in. When
  # the default is written as a value that is never nil (`thawed: false`), a
  # nil there came from the caller.
  class Defaults
    # Values that are never nil, as they are written.
    NEVER_NIL = [
      Prism::TrueNode, Prism::FalseNode, Prism::IntegerNode, Prism::FloatNode, Prism::RationalNode, Prism::ImaginaryNode,
      Prism::StringNode, Prism::InterpolatedStringNode, Prism::SymbolNode, Prism::InterpolatedSymbolNode,
      Prism::ArrayNode, Prism::HashNode, Prism::RangeNode, Prism::RegularExpressionNode, Prism::LambdaNode
    ].freeze #: Array[Class]

    # @rbs @files: Hash[String, Hash[[Integer, Symbol], Array[Symbol]]]

    #: () -> void
    def initialize
      @files = {} #: Hash[String, Hash[[Integer, Symbol], Array[Symbol]]]
    end

    # The optional parameters of `body` whose default is written as a value
    # that is never nil. A method not written with `def`, or a file that does
    # not read, has none: every nil may then be a default.
    #: (UnboundMethod body) -> Array[Symbol]
    def never_nil(body)
      path, line = body.source_location
      return [] unless path && line

      none = [] #: Array[Symbol]
      (@files[path] ||= read(path))[[line, body.original_name]] || none
    end

    private

    #: (String path) -> Hash[[Integer, Symbol], Array[Symbol]]
    def read(path)
      found = {} #: Hash[[Integer, Symbol], Array[Symbol]]
      collect(Prism.parse_file(path).value, found) if File.file?(path)
      found
    rescue SystemCallError
      {}
    end

    #: (Prism::Node node, Hash[[Integer, Symbol], Array[Symbol]] found) -> void
    def collect(node, found)
      if node.is_a?(Prism::DefNode)
        names = [] #: Array[Symbol]
        node.parameters&.optionals&.each { names << _1.name if never_nil?(_1.value) }
        node.parameters&.keywords&.each { names << _1.name if _1.is_a?(Prism::OptionalKeywordParameterNode) && never_nil?(_1.value) }
        # Source locations may give only a line. Two definitions with
        # the same name on that line can disagree on a default.
        key = [node.location.start_line, node.name] #: [Integer, Symbol]
        prior = found.fetch(key, nil)
        found[key] = prior ? prior & names : names
      end
      node.compact_child_nodes.each { collect(_1, found) }
    end

    #: (Prism::Node value) -> bool
    def never_nil?(value) = NEVER_NIL.any? { value.is_a?(_1) }
  end
end
