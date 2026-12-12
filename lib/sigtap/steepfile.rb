# frozen_string_literal: true
# rbs_inline: enabled

require "prism"

module Sigtap
  # Reads the signature folders, checked folders, and libraries a Steepfile
  # names, so a project says them once. It reads the file as text and never
  # runs it: running it needs Steep, which a test process does not load.
  module Steepfile
    Scope = Data.define(
      :signatures, #: Array[String]
      :checked,    #: Array[String]
      :libraries   #: Array[String]
    )

    # What Steep itself assumes for a project with the usual layout.
    DEFAULT = Scope.new(signatures: ["sig"], checked: ["lib"], libraries: []).freeze #: Scope

    WORDS = { signature: :signatures, check: :checked, library: :libraries }.freeze #: Hash[Symbol, Symbol]

    #: (String root) -> Scope
    def self.read(root)
      path = File.join(root, "Steepfile")
      return DEFAULT unless File.file?(path)

      found = { signatures: [], checked: [], libraries: [] } #: Hash[Symbol, Array[String]]
      collect(Prism.parse_file(path).value, found)
      Scope.new(
        signatures: found[:signatures].empty? ? DEFAULT.signatures : found[:signatures].uniq,
        checked: found[:checked].empty? ? DEFAULT.checked : found[:checked].uniq,
        libraries: found[:libraries].uniq
      )
    end

    class << self
      private

      #: (Prism::Node node, Hash[Symbol, Array[String]] found) -> void
      def collect(node, found)
        if node.is_a?(Prism::CallNode) && node.receiver.nil? && (field = WORDS[node.name])
          node.arguments&.arguments&.each do |argument|
            found.fetch(field) << argument.unescaped if argument.is_a?(Prism::StringNode)
          end
        end
        node.compact_child_nodes.each { collect(_1, found) }
      end
    end
  end
end
