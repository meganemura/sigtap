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
    # The fiber's calls that have not returned yet, as runs of WIDTH: the
    # method's key, its arguments, and the fiber's two counts below when it began.
    CALLS = :__sigtap_calls__
    WIDTH = 4
    # Raises not yet rescued, and throws so far, of the fiber.
    RAISED = :__sigtap_raised__
    THROWN = :__sigtap_thrown__
    # The method on top of CALLS, when a rescue clause of its own just ran.
    RESCUED = :__sigtap_rescued__
    BUSY = :__sigtap_busy__

    KINDS = {
      RBS::Test::Errors::ArgumentTypeError => "argument",
      RBS::Test::Errors::ReturnTypeError => "return",
      RBS::Test::Errors::ArgumentError => "arguments",
      RBS::Test::Errors::UnresolvedOverloadingError => "no overload"
    }.freeze #: Hash[Class, String]

    # A watched method: what a finding calls it, where it is defined, its parameters, and its checker.
    Subject = Data.define(
      :label,      #: String
      :at,         #: String?
      :parameters, #: Array[[Symbol, Symbol]]
      :method,     #: untyped
      :checker     #: untyped
    )

    # How far up the stack a finding looks for the line that entered the checked code.
    STACK = 80
    POSITIONAL = %i[req opt rest].freeze #: Array[Symbol]

    # A method that leaves by `raise` or `throw` returns nil to the trace, as
    # a method that returns nil does. A raise is told from a nil by counting:
    # Ruby tells a trace of each raise and of each rescue clause that takes
    # one, so a raise that began after the call and that no clause has taken
    # is the one that ends the call. Ruby tells a trace nothing of a throw or
    # of a `catch`, so after a throw a nil stays in doubt.
    module ThrowSeen
      #: (*untyped) -> bot
      def throw(*)
        Thread.current[THROWN] = Thread.current[THROWN].to_i + 1
        super
      end
    end

    #: () -> void
    def self.raised
      Thread.current[RAISED] = Thread.current[RAISED].to_i + 1
    end

    # `retry` runs a method again in the frame it has: Ruby tells a trace of
    # a second call and of one return. The method on top is remembered here,
    # so the second call can take the place of the first.
    #: (TracePoint tp) -> void
    def self.rescued(tp)
      fiber = Thread.current
      fiber[RAISED] = fiber[RAISED].to_i - 1
      top = fiber[CALLS]&.[](-WIDTH) or return
      fiber[RESCUED] = top if top[1].equal?(tp.method_id) && top[0].equal?(tp.defined_class)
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
      TracePoint.new(:raise) { Tap.raised }.enable
      TracePoint.new(:rescue) { |tp| Tap.rescued(tp) }.enable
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
          file, line = body.source_location
          at = file && "#{@config.place(file)}:#{line}"
          @narrowing&.add(key, "#{prefix}#{name}", at, method, parameters)
          trace(key, body, Subject.new(label: "#{prefix}#{name}", at:, parameters:, method:, checker:))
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
          if fiber[RESCUED].equal?(key)
            fiber[RESCUED] = nil
            calls.pop(WIDTH) if calls[-WIDTH].equal?(key)
          end
          calls << key << locals.map { binding.local_variable_get(_1) } << fiber[RAISED].to_i << fiber[THROWN]
        elsif (start = calls.rindex { _1.equal?(key) })
          fiber[RESCUED] = nil if fiber[RESCUED].equal?(key)
          # A method let go while it ran leaves its call above this one.
          _, values, raised, thrown = calls.slice!(start..)
          result = tp.return_value
          left = result.nil? && (fiber[RAISED].to_i > raised || !thrown.equal?(fiber[THROWN]))
          returned(key, subject, values, result, left)
        end
      end
      tap.enable(target: body)
      @watched[key] = tap
      @ledger.count(:methods)
    rescue ArgumentError
      # Ruby runs `attr_reader` and its like in C, where a trace cannot be set.
      @ledger.count(:untraceable)
    end

    # `early` says the call left by a raise or a throw, and `result` is no return value.
    #: (untyped key, Subject subject, Array[untyped] values, untyped result, bool early) -> void
    def returned(key, subject, values, result, early)
      fiber = Thread.current
      fiber[BUSY] = true
      @ledger.count(:calls)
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
      from, entered = call_site
      errors.each { @ledger.add(finding(subject, _1, from, entered)) }
    end

    # The line that made the call, and, when that line is checked code itself,
    # the first line of the project outside the checked code on the way to it:
    # the test or the script that started it. Read only for a call that broke
    # a signature, so a call that keeps its signature pays nothing for it.
    #: () -> [String?, String?]
    def call_site
      frames = caller_locations(1, STACK) || []
      # Below sigtap's own frames is the watched method, and below that its caller.
      frames = frames.drop_while { _1.path == __FILE__ }.drop(1).reject { _1.path.to_s.start_with?("<internal:") }
      caller = frames.first or return [nil, nil]
      path = caller.absolute_path || caller.path.to_s
      from = "#{@config.place(path)}:#{caller.lineno}"
      return [from, nil] unless @config.checked?(path)

      entry = frames.find { (file = _1.absolute_path) && @config.beside_checked?(file) }
      [from, entry && "#{@config.place(entry.absolute_path.to_s)}:#{entry.lineno}"]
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

    #: (Subject subject, untyped error, String? from, String? entered) -> Finding
    def finding(subject, error, from, entered)
      kind = KINDS.fetch(error.class)
      name = nil #: String?
      expected, given =
        case kind
        when "argument"
          name = argument_name(subject, error.param)
          [error.param.type.to_s, Shape.of(error.value)]
        when "return" then [error.type.to_s, Shape.of(error.value)]
        when "no overload" then [error.method_types.join(" | "), nil]
        else [error.method_type.to_s, nil]
        end
      Finding.new(method: subject.label, kind:, name:, expected:, given:, at: subject.at, from:, entered:)
    end

    # The method's own name for the parameter the checker found wrong. The
    # checker hands back the signature's parameter, which has a name only
    # where the signature gives one, and two keywords of one type look the same.
    #: (Subject subject, untyped param) -> String?
    def argument_name(subject, param)
      function = subject.method.defs.first.type.type
      keyword, = function.required_keywords.merge(function.optional_keywords).find { |_, declared| declared.equal?(param) }
      return keyword.to_s if keyword
      return subject.parameters.find { |kind, _| kind == :keyrest }&.last&.to_s if function.rest_keywords.equal?(param)

      declared = function.required_positionals + function.optional_positionals + [function.rest_positionals].compact + function.trailing_positionals
      locals = subject.parameters.filter_map { |kind, local| local if POSITIONAL.include?(kind) }
      index = declared.index { _1.equal?(param) }
      (index && locals[index] || param.name)&.to_s
    end
  end
end
