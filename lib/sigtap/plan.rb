# frozen_string_literal: true
# rbs_inline: enabled

require "json"
require "fileutils"
require "pathname"
require "rbs"

module Sigtap
  # What a watched process needs of the project's signatures, as `sigtap run`
  # wrote it before it started the command (see Signatures). Loading the
  # whole RBS environment cost each watched process most of a second, and a
  # suite starts many; reading this file costs a fraction of that. A method
  # type is parsed when its class body first ends, so a process pays only for
  # the classes it reaches.
  class Plan
    FILE = "plan.json"
    VARIANCES = { "invariant" => :invariant, "covariant" => :covariant, "contravariant" => :contravariant }.freeze #: Hash[String, RBS::AST::TypeParam::variance]

    # One overload of a method. It stands where RBS::Test's checker expects
    # a `RBS::Definition::Method::TypeDef`: `overloaded_call` reads its
    # `type` and reads annotations via `each_annotation` since rbs 4.3.
    Overload = Data.define(
      :type,       #: RBS::MethodType
      :annotations #: Array[RBS::AST::Annotation]
    )

    class Overload
      #: () -> Enumerator[RBS::AST::Annotation, Array[RBS::AST::Annotation]]
      def each_annotation = annotations.each
    end

    # A method's signature. It stands where RBS::Test's checker expects a
    # `RBS::Definition::Method`: `overloaded_call` reads its `defs` and its
    # `method_types`. Both are RBS::Test's private surface, so a newer rbs
    # may ask for more.
    Signature = Data.define(
      :name,         #: Symbol
      :defs,         #: Array[Overload]
      :method_types, #: Array[RBS::MethodType]
      :annotations   #: Array[String]
    )

    # Publish only the complete file. A link fails if another run has
    # already claimed the directory while we were loading signatures.
    #: (String dir, Hash[String, untyped] document) -> void
    def self.write(dir, document)
      FileUtils.mkdir_p(dir)
      path = File.join(dir, FILE)
      part = "#{path}.#{Process.pid}"
      File.open(part, "wx") do |file|
        begin
          file.write(JSON.generate(document))
          file.close
          File.link(part, path)
        ensure
          File.unlink(part)
        end
      end
    end

    #: (String dir) -> Plan
    def self.read(dir)
      path = File.join(dir, FILE)
      text = begin
        File.read(path)
      rescue Errno::ENOENT
        raise "no #{path}: only a process that `sigtap run` started is watched"
      end
      new(JSON.parse(text))
    end

    # The type parameters a method type gives itself, with the variance and
    # `unchecked` given. RBS gives the `new` it makes from `initialize` the
    # parameters of a generic class, variance and all, and the parser takes
    # no variance on a method's own parameters. The checker never reads
    # them, and a report prints them.
    #: (RBS::AST::TypeParam param, RBS::AST::TypeParam::variance variance, bool unchecked) -> RBS::AST::TypeParam
    def self.param(param, variance, unchecked)
      RBS::AST::TypeParam.new(
        name: param.name, variance:, upper_bound: param.upper_bound_type, lower_bound: param.lower_bound_type,
        location: param.location, default_type: param.default_type
      ).unchecked!(unchecked)
    end

    # Why the signatures did not load, when they did not.
    attr_reader :trouble #: String?
    # The classes the project's signatures give a method to.
    attr_reader :declared #: Array[String]
    # For each of those classes' namespaces, the names in it.
    attr_reader :nested #: Hash[String, Array[Symbol]]

    # @rbs @types: String
    # @rbs @classes: Hash[String, Hash[String, untyped]]
    # @rbs @signatures: Hash[[String, String], Hash[Symbol, Signature]]
    # @rbs @builder: RBS::DefinitionBuilder?

    #: (Hash[String, untyped] document) -> void
    def initialize(document)
      # A plan of signatures that did not load holds its trouble alone.
      none = {} #: Hash[String, untyped]
      @trouble = document["trouble"] #: String?
      @declared = document["declared"] || [] #: Array[String]
      @nested = (document["nested"] || none).transform_values { |names| names.map(&:to_sym) } #: Hash[String, Array[Symbol]]
      @types = document["types"] || "" #: String
      @classes = document["classes"] || none #: Hash[String, Hash[String, untyped]]
      @signatures = {} #: Hash[[String, String], Hash[Symbol, Signature]]
      @builder = nil #: RBS::DefinitionBuilder?
    end

    # Whether the project's signatures declare the class.
    #: (String name) -> bool
    def class?(name) = @classes.key?(name)

    # The instance variables the class's own signatures type, by name.
    #: (String name) -> Array[Symbol]
    def ivars(name) = (@classes.dig(name, "ivars") || []).map(&:to_sym)

    # Why the class's signatures did not build, when they did not.
    #: (String name) -> String?
    def trouble_of(name) = @classes.dig(name, "trouble")

    # The methods the class's signatures give it. `kind` is "instance" or "singleton".
    #: (String name, String kind) -> Hash[Symbol, Signature]
    def signatures(name, kind)
      @signatures[[name, kind]] ||= begin
        table = @classes.fetch(name)
        variables = table.fetch("params").map(&:to_sym) #: Array[Symbol]
        # A class whose signatures did not build may lack a kind.
        methods = table[kind] || {} #: Hash[String, Hash[String, untyped]]
        methods.to_h do |method, entry|
          defs = entry.fetch("defs").map { overload(_1, variables) } #: Array[Overload]
          [method.to_sym, Signature.new(name: method.to_sym, defs:, method_types: defs.map(&:type), annotations: entry.fetch("annotations"))]
        end
      end
    end

    # What the checker asks of the signatures beside a method's own types:
    # the type parameters of a class, an interface, an alias. They are made
    # into an environment of their own, once.
    #: () -> RBS::DefinitionBuilder
    def builder
      @builder ||= begin
        buffer = RBS::Buffer.new(name: Pathname(FILE), content: @types)
        _, directives, declarations = RBS::Parser.parse_signature(buffer)
        env = RBS::Environment.new
        env.add_source(RBS::Source::RBS.new(buffer, directives, declarations))
        RBS::DefinitionBuilder.new(env: env.resolve_type_names)
      end
    end

    private

    #: (Hash[String, untyped] entry, Array[Symbol] variables) -> Overload
    def overload(entry, variables)
      type = RBS::Parser.parse_method_type(entry.fetch("type"), variables:, require_eof: true) or raise "an empty method type"
      if (marks = entry["variance"])
        params = type.type_params.zip(marks).map { |param, (variance, unchecked)| Plan.param(param, VARIANCES.fetch(variance), unchecked) }
        type = type.update(type_params: params)
      end
      Overload.new(type:, annotations: entry.fetch("annotations").map { RBS::AST::Annotation.new(string: _1, location: nil) })
    end
  end
end
