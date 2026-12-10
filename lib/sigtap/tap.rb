# frozen_string_literal: true
# rbs_inline: enabled

require "pathname"
require "logger"
require "rbs"
require "rbs/test"

module Sigtap
  # Watches the methods of the project with one TracePoint per method and
  # checks what it sees with RBS::Test's type checker. This is the one file
  # that touches RBS::Test, whose checker and call record are not a public API.
  #
  # RBS::Test's own hook wraps a method in a method of the same name, which
  # puts a frame on the stack that code reading its caller can see. A
  # TracePoint on the method adds no frame, and a method that is let go costs
  # nothing again. The price: a block's arguments and result are not seen,
  # and a method Ruby does not run as Ruby code (`attr_reader`) cannot be
  # watched.
  class Tap
    NAME_OF = Module.instance_method(:name) #: UnboundMethod
    # How many elements of a collection the checker looks at, RBS::Test's own default.
    COLLECTION_SAMPLE = 100
    # Kinds of parameter whose value is an argument of the call.
    ARGUMENTS = %i[req opt rest keyreq key keyrest].freeze #: Array[Symbol]
    FIRM = { opt: :req, key: :keyreq }.freeze #: Hash[Symbol, Symbol]
    # The fiber's calls that have not returned yet, and its raises and throws so far.
    CALLS = :__sigtap_calls__
    EXITS = :__sigtap_exits__
    BUSY = :__sigtap_busy__

    KINDS = {
      RBS::Test::Errors::ArgumentTypeError => "argument",
      RBS::Test::Errors::ReturnTypeError => "return",
      RBS::Test::Errors::ArgumentError => "arguments",
      RBS::Test::Errors::UnresolvedOverloadingError => "no overload"
    }.freeze #: Hash[Class, String]

    # A watched method: what a finding calls it, its parameters, and its checker.
    Subject = Data.define(
      :label,      #: String
      :parameters, #: Array[[Symbol, Symbol]]
      :method,     #: untyped
      :checker     #: untyped
    )

    # A method that leaves by `throw` returns nil to the trace, as a method
    # that returns nil does. Ruby tells a trace of a raise and not of a throw.
    module ThrowSeen
      #: (*untyped) -> bot
      def throw(*)
        Tap.left_early
        super
      end
    end

    #: () -> void
    def self.left_early
      Thread.current[EXITS] = Thread.current[EXITS].to_i + 1
    end

    #: (Config config, Ledger ledger) -> Tap
    def self.start(config, ledger)
      tap = new(config, ledger)
      tap.watch_new_classes
      tap
    end

    #: (Config config, Ledger ledger) -> void
    def initialize(config, ledger)
      @config = config
      @ledger = ledger
      @sampling = Sampling.parse(config.sample)
      @lock = Mutex.new
      @watched = {} #: Hash[untyped, TracePoint]
      @defaults = Defaults.new
      @narrowing = config.narrow ? Narrowing.new : nil #: Narrowing?
      RBS.logger_level = Logger::FATAL
      @builder = load_signatures
    end

    # The rows of `--narrow` for the report, none without it.
    #: () -> Array[Hash[String, untyped]]
    def narrowings = @narrowing&.rows || []

    # A class is watched when its body ends: its methods exist by then.
    #: () -> void
    def watch_new_classes
      return unless @builder

      Kernel.prepend(ThrowSeen)
      TracePoint.new(:raise) { Tap.left_early }.enable
      TracePoint.new(:end) { |tp| class_ended(tp.self, tp.path) }.enable
    end

    #: (Module klass, String? path) -> void
    def class_ended(klass, path)
      builder = @builder or return
      name = NAME_OF.bind_call(klass) or return
      return unless @config.watch_class?(name, path)

      type_name = RBS::TypeName.parse("::#{name}")
      return unless builder.env.module_name?(type_name)

      @ledger.count(:classes) unless @watched.key?(klass)
      @watched[klass] ||= TracePoint.new { nil }
      watch(builder, klass, "#{name}#", builder.build_instance(type_name), type_name)
      watch(builder, klass.singleton_class, "#{name}.", builder.build_singleton(type_name), type_name)
    rescue Exception => e # rubocop:disable Lint/RescueException
      @ledger.trouble(name || klass.inspect, e)
    end

    private

    #: () -> RBS::DefinitionBuilder?
    def load_signatures
      loader = RBS::EnvironmentLoader.new
      @config.scope.libraries.each { loader.add(library: _1, version: nil) }
      @config.signature_dirs.each { loader.add(path: Pathname(_1)) }
      RBS::DefinitionBuilder.new(env: RBS::Environment.from_loader(loader).resolve_type_names)
    rescue StandardError, RBS::BaseError => e
      @ledger.trouble("signatures", e)
      nil
    end

    #: (RBS::DefinitionBuilder builder, Module owner, String prefix, untyped definition, RBS::TypeName type_name) -> void
    def watch(builder, owner, prefix, definition, type_name)
      none = [] #: Array[Module]
      checker = RBS::Test::TypeCheck.new(
        self_class: owner, builder: builder, sample_size: COLLECTION_SAMPLE, unchecked_classes: none, instance_class: Object, class_class: Module
      )
      own = owner.instance_methods(false) + owner.private_instance_methods(false)
      definition.methods.each do |name, method|
        next unless own.include?(name) && method.implemented_in == type_name
        next if method.annotations.any? { _1.string == "rbs:test:skip" } || @config.skips.include?("#{prefix}#{name}")

        body = owner.instance_method(name)
        # An alias runs the body of the method it names, and one trace sees both.
        key = [owner, body.original_name]
        next if @watched.key?(key) || body.original_name != name

        # An optional parameter whose default is never nil always has an
        # argument worth a check, as a required one has.
        firm = @defaults.never_nil(body)
        parameters = [] #: Array[[Symbol, Symbol]]
        body.parameters.each do |parameter|
          kind = parameter[0] #: Symbol
          local = parameter[1] #: Symbol?
          next unless ARGUMENTS.include?(kind)

          # A parameter with no name (`*`, a destructured one) cannot be read.
          local ||= :*
          parameters << [firm.include?(local) ? FIRM.fetch(kind, kind) : kind, local]
        end
        if parameters.all? { |_, local| local.to_s.match?(/\A[a-z_]/i) }
          @narrowing&.add(key, "#{prefix}#{name}", method, parameters)
          trace(key, body, Subject.new(label: "#{prefix}#{name}", parameters:, method:, checker:))
        else
          @ledger.count(:unreadable)
        end
      end
    end

    #: (untyped key, UnboundMethod body, Subject subject) -> void
    def trace(key, body, subject)
      locals = subject.parameters.map { |_, local| local }
      owner, name = key
      tap = TracePoint.new(:call, :return) do |tp|
        fiber = Thread.current
        # Methods can share one body (`module_function`, `define_method` in a
        # loop), and a trace on the body fires for each of them.
        next if fiber[BUSY] || !tp.method_id.equal?(name) || !tp.defined_class.equal?(owner)

        calls = (fiber[CALLS] ||= [])
        if tp.event == :call
          binding = tp.binding or next
          calls << key << locals.map { binding.local_variable_get(_1) } << fiber[EXITS]
        elsif (start = calls.rindex { _1.equal?(key) })
          # A method let go while it ran leaves its call above this one.
          _, values, exits = calls.slice!(start..)
          returned(key, subject, values, tp.return_value, !exits.equal?(fiber[EXITS]))
        end
      end
      tap.enable(target: body)
      @watched[key] = tap
      @ledger.count(:methods)
    rescue ArgumentError
      # Ruby runs `attr_reader` and its like in C, where a trace cannot be set.
      @ledger.count(:untraceable)
    end

    #: (untyped key, Subject subject, Array[untyped] values, untyped result, bool left_early) -> void
    def returned(key, subject, values, result, left_early)
      fiber = Thread.current
      fiber[BUSY] = true
      @ledger.count(:calls)
      # A nil after a raise or a throw is most often the raise or the throw, so it is no return value.
      early = left_early && result.nil?
      shape = [values.map { Shape.of(_1) }, early ? :early : Shape.of(result)]
      verdict = @lock.synchronize { @sampling.see(key, shape) }
      check(subject, values, result, early) if verdict.check
      @narrowing&.see(key, values, result, early) { |value, type| subject.checker.value(value, type) }
      # A method stays watched while its calls can still use a type no call has used.
      if verdict.release && !@narrowing&.pending?(key)
        @watched[key]&.disable
        @ledger.count(:released)
      end
    rescue Exception => e # rubocop:disable Lint/RescueException
      @ledger.trouble(subject.label, e)
    ensure
      Thread.current[BUSY] = false
    end

    #: (Subject subject, Array[untyped] values, untyped result, bool early) -> void
    def check(subject, values, result, early)
      @ledger.count(:checks)
      errors = [] #: Array[untyped]
      readings(subject.parameters, values).each do |arguments|
        # Whether the caller gave a block is not seen, so a call passes when it passes either way.
        [true, false].each do |block_given|
          found = errors_of(subject, arguments, result, early, block_given)
          return if found.empty?

          # Of the readings that fail, the one that fails least is the likeliest call.
          errors = found if errors.empty? || found.size < errors.size
        end
      end
      errors.each { @ledger.add(finding(subject.label, _1)) }
    end

    #: (Subject subject, Array[untyped] arguments, untyped result, bool early, bool block_given) -> Array[untyped]
    def errors_of(subject, arguments, result, early, block_given)
      call = early ? RBS::Test::ArgumentsReturn.exception(arguments:, exception: nil) : RBS::Test::ArgumentsReturn.return(arguments:, value: result)
      trace = RBS::Test::CallTrace.new(method_name: subject.method.defs.first.member.name, method_call: call, block_calls: [], block_given:)
      found = [] #: Array[untyped]
      subject.checker.overloaded_call(subject.method, trace.method_name, trace, errors: found).select { KINDS.key?(_1.class) }
    end

    # The argument lists the call may have had. A trace sees each parameter's
    # value after the defaults are in, so it cannot tell an optional argument
    # of nil from one the caller left out. The second reading leaves those out.
    #: (Array[[Symbol, Symbol]] parameters, Array[untyped] values) -> Array[Array[untyped]]
    def readings(parameters, values)
      full = arguments(parameters, values, drop_nil: false)
      short = arguments(parameters, values, drop_nil: true)
      full == short ? [full] : [full, short]
    end

    #: (Array[[Symbol, Symbol]] parameters, Array[untyped] values, drop_nil: bool) -> Array[untyped]
    def arguments(parameters, values, drop_nil:)
      positional = [] #: Array[untyped]
      keywords = {} #: Hash[Symbol, untyped]
      optional = [] #: Array[untyped]
      parameters.each_with_index do |(kind, local), index|
        value = values[index]
        case kind
        when :req then positional.concat(optional.shift(optional.size)) << value
        when :opt then optional << value
        when :rest then positional.concat(optional.shift(optional.size)).concat(value)
        when :keyreq then keywords[local] = value
        when :key then keywords[local] = value unless drop_nil && value.nil?
        when :keyrest then keywords.merge!(value)
        end
      end
      optional.pop while drop_nil && !optional.empty? && optional.last.nil?
      positional.concat(optional)
      keywords.empty? ? positional : positional << keywords
    end

    #: (String method, untyped error) -> Finding
    def finding(method, error)
      kind = KINDS.fetch(error.class)
      case kind
      when "argument" then Finding.new(method:, kind:, expected: error.param.type.to_s, given: Shape.of(error.value))
      when "return" then Finding.new(method:, kind:, expected: error.type.to_s, given: Shape.of(error.value))
      when "no overload" then Finding.new(method:, kind:, expected: error.method_types.join(" | "), given: nil)
      else Finding.new(method:, kind:, expected: error.method_type.to_s, given: nil)
      end
    end
  end
end
