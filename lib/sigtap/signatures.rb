# frozen_string_literal: true
# rbs_inline: enabled

require "logger"
require "pathname"
require "stringio"
require "yaml"
require "rbs"
require_relative "plan"
require_relative "ledger"

module Sigtap
  # Loads the project's signatures once, in the `sigtap run` process, and
  # writes down what a watched process needs of them as a plan: the methods
  # of each class the project's signatures declare, and, as RBS text, only
  # what RBS::Test's checker asks the environment for while it checks a
  # value. Only `sigtap run` loads this file.
  #
  # The plan is read back here before any process uses it, and a class
  # whose method types do not read back the same is not watched. So a
  # process checks against the plan alone, and never against the full
  # environment: there is one way a call is checked.
  class Signatures
    # What Ruby raises for a signal or an exit. It ends the command, not the plan.
    THEIRS = [SignalException, SystemExit, NoMemoryError].freeze #: Array[singleton(Exception)]
    KINDS = { "instance" => :build_instance, "singleton" => :build_singleton }.freeze #: Hash[String, Symbol]

    # The plan's document. It never raises: signatures that do not load
    # are the plan's trouble, and the watched processes say so.
    #: (Config config) -> Hash[String, untyped]
    def self.plan(config)
      RBS.logger_level = Logger::FATAL
      new(config).document
    rescue StandardError, RBS::BaseError => e
      { "trouble" => Ledger.describe(e) }
    end

    # @rbs @env: RBS::Environment
    # @rbs @builder: RBS::DefinitionBuilder
    # @rbs @folders: Array[String]
    # @rbs @names: Hash[RBS::TypeName, bool]
    # @rbs @built: Hash[[String, String, String], Array[RBS::MethodType]]

    #: (Config config) -> void
    def initialize(config)
      loader = RBS::EnvironmentLoader.new
      config.scope.libraries.each { loader.add(library: _1, version: nil) }
      # RBS reads a gem's manifest when loading it by name. A checkout
      # is loaded by path, so its own dependencies need to be added here.
      config.signature_dirs.each do |dir|
        loader.add(path: Pathname(dir))
        manifest = File.join(dir, "manifest.yaml")
        next unless File.file?(manifest)

        dependencies = YAML.safe_load_file(manifest)&.fetch("dependencies", nil)
        dependencies&.each { |dep| loader.add(library: dep.fetch("name"), version: nil) }
      end
      @env = RBS::Environment.from_loader(loader).resolve_type_names
      @builder = RBS::DefinitionBuilder.new(env: @env) #: RBS::DefinitionBuilder
      @folders = config.signature_dirs.map { File.join(_1, "") } #: Array[String]
      # Every type name the written method types speak of.
      @names = {} #: Hash[RBS::TypeName, bool]
      # The method types as they were built, to compare with what the plan reads back.
      @built = {} #: Hash[[String, String, String], Array[RBS::MethodType]]
    end

    #: () -> Hash[String, untyped]
    def document
      declared = [] #: Array[String]
      nested = {} #: Hash[String, Array[String]]
      classes = {} #: Hash[String, Hash[String, untyped]]
      @env.class_decls.each do |type_name, entry|
        decls = [] #: Array[untyped]
        entry.each_decl { decls << _1 if own?(_1) }
        next if decls.empty?

        name = type_name.to_s.delete_prefix("::")
        classes[name] = table(name, type_name, entry)
        next unless decls.any? { |decl| decl.members.any?(RBS::AST::Members::MethodDefinition) }

        declared << name
        around = type_name.namespace.to_s.delete_prefix("::").delete_suffix("::")
        (nested[around] ||= []) << type_name.name.to_s
      end
      document = { "declared" => declared, "nested" => nested, "types" => types, "classes" => classes }
      read_back(document)
    end

    private

    # A declaration in one of the project's own signature folders.
    #: (untyped decl) -> bool
    def own?(decl)
      file = decl.location&.buffer&.name.to_s
      @folders.any? { file.start_with?(_1) }
    end

    # A class whose signatures do not build keeps the methods built before
    # that and says why, as a watched process did when it built them itself.
    #: (String name, RBS::TypeName type_name, untyped entry) -> Hash[String, untyped]
    def table(name, type_name, entry)
      table = { "params" => entry.type_params.map { _1.name.to_s } } #: Hash[String, untyped]
      begin
        KINDS.each do |kind, build|
          definition = @builder.public_send(build, type_name)
          table[kind] = methods(name, kind, definition, type_name)
          table["ivars"] = ivars(definition, type_name) if kind == "instance"
        end
      rescue SignalException, SystemExit, NoMemoryError
        raise
      rescue Exception => e # rubocop:disable Lint/RescueException
        table["trouble"] = Ledger.describe(e)
      end
      table
    end

    # The instance variables the class's own signatures give a type that is
    # not untyped. `--ivars` watches library code for writes of these: a type
    # of one holds only while nothing outside the project writes it.
    #: (RBS::Definition definition, RBS::TypeName type_name) -> Array[String]
    def ivars(definition, type_name)
      definition.instance_variables.filter_map do |name, variable|
        name.to_s if variable.declared_in == type_name && !variable.type.is_a?(RBS::Types::Bases::Any)
      end
    end

    # The methods the class implements itself, which are the ones a process can watch.
    #: (String name, String kind, RBS::Definition definition, RBS::TypeName type_name) -> Hash[String, untyped]
    def methods(name, kind, definition, type_name)
      found = {} #: Hash[String, untyped]
      definition.methods.each do |method_name, method|
        next unless method.implemented_in == type_name

        @built[[name, kind, method_name.to_s]] = method.method_types
        found[method_name.to_s] = {
          "annotations" => method.annotations.map(&:string),
          "defs" => method.defs.map { overload(_1) }
        }
      end
      found
    end

    #: (RBS::Definition::Method::TypeDef type_def) -> Hash[String, untyped]
    def overload(type_def)
      type = type_def.type
      # rbs 4.3 can build a method whose parameter or return type is
      # missing. Keep the error on its class before writing the plan.
      type.each_type { @builder.validate_type_presence(_1) }
      mention_method_type(type)
      plain = type.update(type_params: type.type_params.map { Plan.param(_1, :invariant, false) })
      annotations = type_def.each_annotation.to_a
      entry = { "type" => plain.to_s, "annotations" => annotations.map(&:string) } #: Hash[String, untyped]
      entry["variance"] = type.type_params.map { [_1.variance.to_s, _1.unchecked?] } unless plain == type
      entry
    end

    #: (RBS::MethodType type) -> void
    def mention_method_type(type)
      mention_params(type.type_params)
      type.each_type { mention(_1) }
    end

    #: (Array[RBS::AST::TypeParam] params) -> void
    def mention_params(params)
      params.each { |param| [param.upper_bound_type, param.lower_bound_type, param.default_type].compact.each { mention(_1) } }
    end

    #: (untyped type) -> void
    def mention(type)
      case type
      when RBS::Types::ClassInstance, RBS::Types::ClassSingleton, RBS::Types::Interface, RBS::Types::Alias
        @names[type.name] = true
      end
      type.each_type { mention(_1) }
    end

    # The checker asks the environment for three things: the type
    # parameters of a class (`normalized_module_class_entry`), an interface
    # (`build_interface`), and an alias (`expand_alias2`). So an interface and
    # an alias are written whole, and the names they speak of are written
    # too, until no new name comes; a class is written as its name and its
    # type parameters. Every namespace of a written name is written as a
    # class or a module, because `build_interface` asks for it.
    #: () -> String
    def types
      text = +""
      done = {} #: Hash[RBS::TypeName, bool]
      stubs = {} #: Hash[RBS::TypeName, bool]
      until (todo = @names.keys.reject { done.key?(_1) }).empty?
        todo.each do |name|
          done[name] = true
          namespace = name.namespace
          until namespace.empty?
            @names[namespace.to_type_name] = true
            namespace = namespace.parent
          end
          if name.interface? then text << interface(name)
          elsif name.alias? then text << type_alias(name)
          elsif (entry = @env.module_class_entry(name, normalized: true))
            stubs[name] = true
            mention_params(entry.type_params)
          end
        end
      end
      stubs.keys.map { stub(_1) }.join + text
    end

    #: (RBS::TypeName name) -> String
    def interface(name)
      decl = @env.interface_decls[name]&.decl or return ""
      mention_params(decl.type_params)
      decl.members.each do |member|
        case member
        when RBS::AST::Members::MethodDefinition then member.overloads.each { mention_method_type(_1.method_type) }
        when RBS::AST::Members::Include
          @names[member.name] = true
          member.args.each { mention(_1) }
        end
      end
      write(decl)
    end

    #: (RBS::TypeName name) -> String
    def type_alias(name)
      decl = @env.type_alias_decls[name]&.decl or return ""
      mention_params(decl.type_params)
      mention(decl.type)
      write(decl)
    end

    # A class alias is written under its own name, with the type parameters
    # of the class it names: the checker asks for it by its own name.
    #: (RBS::TypeName name) -> String
    def stub(name)
      entry = @env.module_class_entry(name, normalized: true) or return ""
      params = entry.type_params
      word = entry.is_a?(RBS::Environment::ClassEntry) ? "class" : "module"
      "#{word} #{name}#{"[#{params.join(", ")}]" unless params.empty?}\nend\n"
    end

    #: (RBS::AST::Declarations::t decl) -> String
    def write(decl)
      out = StringIO.new
      RBS::Writer.new(out:).write([decl])
      out.string
    end

    # The plan as a watched process will read it. A method type that does
    # not read back as the type it was written from takes its class out of
    # the plan, and an interface or an alias that does not build takes all.
    #: (Hash[String, untyped] document) -> Hash[String, untyped]
    def read_back(document)
      plan = Plan.new(document)
      classes = document.fetch("classes") #: Hash[String, Hash[String, untyped]]
      classes.each do |name, table|
        wrong = misread(plan, name)
        classes[name] = { "params" => table.fetch("params"), "trouble" => wrong[0, 300] } if wrong
      end
      builder = plan.builder
      builder.env.interface_decls.each_key { builder.build_interface(_1) }
      builder.env.type_alias_decls.each do |alias_name, entry|
        builder.expand_alias2(alias_name, entry.decl.type_params.map { RBS::Types::Bases::Any.new(location: nil) })
      end
      document
    end

    # The first method of the class whose types read back otherwise, and how.
    #: (Plan plan, String name) -> String?
    def misread(plan, name)
      KINDS.each_key do |kind|
        plan.signatures(name, kind).each_value do |signature|
          built = @built.fetch([name, kind, signature.name.to_s])
          next if signature.method_types == built

          return "#{name}#{kind == "instance" ? "#" : "."}#{signature.name}: #{built.join(" | ")} reads back as #{signature.method_types.join(" | ")}"
        end
      end
      nil
    rescue StandardError, RBS::BaseError => e
      Ledger.describe(e)
    end
  end
end
