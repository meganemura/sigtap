# frozen_string_literal: true
# rbs_inline: enabled

require "logger"
require "rbs"
require "rbs/test"
require_relative "plan"
require_relative "frames"

module Sigtap
  # Watches the methods of the project with one TracePoint per method and
  # checks what it sees with RBS::Test's type checker. This is the one file
  # that calls RBS::Test, whose checker and call record are not a public API.
  # What it checks against is the plan that `sigtap run` wrote, never the
  # signature files themselves.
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
      :method,     #: Plan::Signature
      :checker     #: untyped
    )

    # How far up the stack a finding looks for the line that entered the checked code.
    STACK = 80
    # Where sigtap's own files are: a frame from there is no caller of the watched code.
    HERE = File.join(__dir__.to_s, "") #: String
    POSITIONAL = %i[req opt rest].freeze #: Array[Symbol]
    # Stands where a return value would in the shape of a call that left by a
    # raise or a throw. No value a method returns is equal to it.
    LEFT = Object.new.freeze #: Object
    # sigtap rescues whatever its own code raises, so the watched code never
    # sees it. An exception that another thread, a timeout, or a signal sends
    # to the thread is not sigtap's: while sigtap works it waits, and it is
    # raised when the watched code is back. Without this, a timeout that
    # arrived during a check was written down as a check that broke, and the
    # code it was meant to stop ran on.
    NOT_NOW = { Object => :never }.freeze #: Hash[Class, Symbol]
    # What Ruby raises for a signal or an exit even through NOT_NOW (an
    # Interrupt before Ruby 4.0). sigtap's code raises none of these.
    THEIRS = [SignalException, SystemExit, NoMemoryError].freeze #: Array[singleton(Exception)]
    # What a call that kept its signature broke. Most checks end here, so they share one array.
    KEPT = Array.new.freeze #: Array[Finding]

    # Ask Ruby itself, even when a collection overrides these methods.
    FROZEN = Kernel.instance_method(:frozen?) #: UnboundMethod
    SINGLETON_METHODS = Kernel.instance_method(:singleton_methods) #: UnboundMethod

    # One checker serves every receiver of a method. Keep the broad bounds
    # for instance and class even with the context API introduced in rbs 4.3.
    Context = Data.define(
      :self_class,     #: Module
      :instance_class, #: Module
      :class_class     #: Module
    )

    # RBS::Test's checker, with what it does to the watched program taken
    # out. It picks the elements of a long list with `rand`, which moves the
    # program's own random numbers on, and it runs an Enumerator to see what
    # it yields, which uses up whatever the enumerator reads. The watched
    # code must see neither. So a long list is looked at in even steps, which
    # also makes two runs look at the same elements, and an Enumerator is
    # checked by its class alone.
    class Checker < RBS::Test::TypeCheck
      ENUMERATOR = RBS::TypeName.parse("::Enumerator") #: RBS::TypeName
      # A namespace can override its reflection methods. Checking a value
      # must not run those methods or take their answers for Ruby's lookup.
      DEFINED = Module.instance_method(:const_defined?) #: UnboundMethod
      AUTOLOAD = Module.instance_method(:autoload?) #: UnboundMethod
      GET = Module.instance_method(:const_get) #: UnboundMethod

      # @rbs @aliases: Hash[untyped, untyped]

      #: (**untyped) -> void
      def initialize(**)
        super
        # By the type itself: a type in a signature is one object for as long as the process runs.
        @aliases = {} #: Hash[untyped, untyped]
        @aliases.compare_by_identity
      end

      #: (Array[untyped] array) ?{ (untyped) -> void } -> untyped
      def each_sample(array, &block)
        return enum_for(:each_sample, array) unless block

        size = array.size
        return array.each(&block) unless size > sample_size

        step = size.fdiv(sample_size)
        sample_size.times { |turn| block.call(array[(turn * step).floor]) }
      end

      #: (untyped val, untyped type) -> bool
      def value(val, type)
        case type
        when RBS::Types::ClassInstance
          # A reload or a test double can replace a constant while the signature
          # stays the same. Resolve it again without triggering an autoload.
          klass = get_class(type.name) or return false
          return false unless RBS::Test.call(val, RBS::Test::IS_AP, klass)

          args = type.args
          return true if args.empty? || klass.equal?(::Enumerator)
          return each_sample(val).all? { |element| value(element, args[0]) } if klass.equal?(::Array) && args.size == 1
        when RBS::Types::Alias
          return value(val, @aliases[type] ||= builder.expand_alias2(type.name.absolute!, type.args))
        when RBS::Types::Record
          return RBS::Test.call(val, RBS::Test::IS_AP, ::Hash) && type.fields.all? { |key, field| field(val, key, field) }
        end

        super
      end

      # RBS::Test reads a constant by its name, which loads a class that
      # waits on an `autoload`. No value is of a class that is not loaded
      # yet, so such a class is as good as missing, and stays not loaded.
      #: (RBS::TypeName type_name) -> Module?
      def get_class(type_name)
        scope = Object #: untyped
        [*type_name.namespace.path, type_name.name].each do |segment|
          return nil unless Module === scope && DEFINED.bind_call(scope, segment, false) && !AUTOLOAD.bind_call(scope, segment, false)

          scope = GET.bind_call(scope, segment, false)
        end
        scope if Module === scope
      rescue NameError
        nil
      end

      private

      # Ruby packs nonempty keywords into one positional Hash. RBS::Test
      # rejects that parameter when any key is optional, even if another
      # key guarantees a Hash. A **nil parameter must still rule this out.
      #: (untyped parameters, untyped method_type) -> bool
      def callable_argument?(parameters, method_type)
        return super unless parameters.length == 1 && parameters.first.first == :req

        function = method_type.type
        return super unless RBS::Types::Function === function
        return super if function.required_keywords.empty? || function.optional_keywords.empty?

        return super unless function.required_positionals.empty? && function.optional_positionals.empty? &&
                            !function.rest_positionals && function.trailing_positionals.empty?

        true
      end

      # A hash that makes a value for a key it lacks (`Hash.new { ... }`)
      # would make one for the check, and often keeps it. What it would
      # make is not known without asking, so such a key passes.
      #: (Hash[untyped, untyped] hash, untyped key, untyped type) -> bool
      def field(hash, key, type)
        return value(hash[key], type) if hash.key?(key)

        !hash.default_proc.nil? || !hash.default.nil? || value(nil, type)
      end
    end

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

    # @rbs @config: Config
    # @rbs @ledger: Ledger
    # @rbs @sampling: Sampling::All | Sampling::NewShapes
    # @rbs @lock: Thread::Mutex
    # @rbs @watched: Hash[untyped, TracePoint]
    # @rbs @static: Hash[untyped, [String, UnboundMethod, Array[String]]]
    # @rbs @defaults: Defaults
    # @rbs @narrowing: Narrowing?
    # @rbs @untyped: Untyped?
    # @rbs @reached: Hash[String, bool]
    # @rbs @plan: Plan
    # @rbs @frames: Frames?

    #: (Config config, Ledger ledger) -> void
    def initialize(config, ledger)
      @config = config
      @ledger = ledger
      @sampling = Sampling.parse(config.sample)
      @lock = Mutex.new
      @watched = {} #: Hash[untyped, TracePoint]
      @static = {} #: Hash[untyped, [String, UnboundMethod, Array[String]]]
      @defaults = Defaults.new
      @narrowing = config.narrow ? Narrowing.new : nil #: Narrowing?
      @untyped = config.untyped ? Untyped.new : nil #: Untyped?
      @reached = {} #: Hash[String, bool]
      RBS.logger_level = Logger::FATAL
      @plan = Plan.read(config.dir)
      @frames = config.ivars ? Frames.new(config) : nil #: Frames?
      trouble = @plan.trouble
      @ledger.troubled("signatures", trouble) if trouble
    end

    # What the process has to say beside its findings: the classes its
    # signatures give methods to, the ones whose body it saw, and the ones
    # that exist with no body in the checked code (a library's class that the
    # project wrote a signature for), and the rows of `--narrow` and `--untyped`.
    #: () -> Array[Hash[String, untyped]]
    def rows
      declared = @plan.declared
      elsewhere = declared.reject { @reached.key?(_1) }.select { exists?(_1) }
      [{ "classes" => { "declared" => declared, "reached" => @reached.keys, "elsewhere" => elsewhere } }] +
        (@narrowing&.rows || []) + (@untyped&.rows || []) + refuted + (@frames&.rows || [])
    end

    # The annotation of a signature derived under a hypothesis, before its
    # name. Each such hypothesis (the static one, that the def a static
    # reading of the source found is what answers; the closed one, that the
    # calls the source makes of a def that writes code are all its calls)
    # is refuted where another body answers the method.
    HYPOTHESIS = "hypothesis: " #: String

    # The methods under a hypothesis whose body, at the end of the
    # process, is no longer the one their class body ended with: another
    # definition replaced it, a module prepended to the class answers
    # ahead of it, or it was removed. Each refutes the hypothesis, and with
    # it every type derived under it.
    #: () -> Array[Hash[String, untyped]]
    def refuted
      lookup = Module.instance_method(:instance_method)
      @static.flat_map do |(owner, name), (label, body, hypotheses)|
        now = begin
          lookup.bind_call(owner, name)
        rescue NameError
          nil
        end
        next [] if now == body

        at = now&.source_location
        answers = now.nil? ? "nothing" : at ? "#{@config.place(at[0])}:#{at[1]}" : "a method in C"
        hypotheses.map { { "refuted" => { "hypothesis" => _1, "method" => label, "answers" => answers } } }
      end
    end

    # A class is watched when its body ends: its methods exist by then.
    #: () -> void
    def watch_new_classes
      return if @plan.trouble

      Kernel.prepend(ThrowSeen)
      TracePoint.new(:raise) { Tap.raised }.enable
      TracePoint.new(:rescue) { |tp| Tap.rescued(tp) }.enable
      TracePoint.new(:end) { |tp| class_ended(tp.self, tp.path) }.enable
    end

    #: (Module klass, String? path) -> void
    def class_ended(klass, path)
      return if @plan.trouble

      name = NAME_OF.bind_call(klass) or return
      return unless @config.watch_class?(name, path) && @plan.class?(name)

      Thread.handle_interrupt(NOT_NOW) do
        @reached[name] = true
        watch(klass, "#{name}#", @plan.signatures(name, "instance"))
        watch(klass.singleton_class, "#{name}.", @plan.signatures(name, "singleton"))
        @frames&.class_ended(klass, @plan.ivars(name))
        # A class whose signatures did not build keeps what built before
        # that, and the classes inside it wait for their own bodies.
        trouble = @plan.trouble_of(name)
        trouble ? @ledger.troubled(name, trouble) : bodiless(klass, name, path)
      rescue SignalException, SystemExit, NoMemoryError
        raise
      rescue Exception => e # rubocop:disable Lint/RescueException
        @ledger.trouble(name, e)
      end
    end

    private

    # Whether a class of that name is there. It is asked as the process
    # ends, so it must load nothing: a constant that waits for its autoload
    # is not there.
    #: (String name) -> bool
    def exists?(name)
      around = Object #: Module
      name.split("::").each do |constant|
        return false if around.autoload?(constant, false) || !around.const_defined?(constant, false)

        inner = around.const_get(constant, false)
        return false unless inner.is_a?(Module)

        around = inner
      end
      true
    rescue Exception # rubocop:disable Lint/RescueException
      false
    end

    # A class made by `Data.define`, `Struct.new`, or `Class.new` has no body
    # that ends. It is a constant of the class around it by the time that
    # one's body ends, so it is watched then.
    #: (Module klass, String name, String? path) -> void
    def bodiless(klass, name, path)
      @plan.nested[name]&.each do |constant|
        next if @reached.key?("#{name}::#{constant}") || klass.autoload?(constant) || !klass.const_defined?(constant, false)

        inner = klass.const_get(constant, false)
        class_ended(inner, path) if inner.is_a?(Module)
      end
    end

    # `signatures` holds only the methods the class implements itself.
    #: (Module owner, String prefix, Hash[Symbol, Plan::Signature] signatures) -> void
    def watch(owner, prefix, signatures)
      return if signatures.empty?

      none = [] #: Array[Module]
      context = Context.new(owner, Object, Module)
      options = RBS::Test::TypeCheck.method_defined?(:context) ? { context: context } : context.to_h
      checker = Checker.new(**options, builder: @plan.builder, sample_size: COLLECTION_SAMPLE, unchecked_classes: none)
      own = owner.instance_methods(false) + owner.private_instance_methods(false)
      signatures.each do |name, method|
        next unless own.include?(name)

        label = "#{prefix}#{name}"
        next @ledger.unwatched(label, "skipped") if method.annotations.include?("rbs:test:skip") || @config.skips.include?(label)
        next @ledger.unwatched(label, "unasked") unless @config.asked?(prefix.chop, label)

        body = owner.instance_method(name)
        # An alias runs the body of the method it names, and one trace sees both.
        key = [owner, body.original_name]
        next if @watched.key?(key) || body.original_name != name

        # A type derived under a hypothesis holds only while the def its
        # signature was read from is the one that answers.
        hypotheses = method.annotations.filter_map { _1.delete_prefix(HYPOTHESIS) if _1.start_with?(HYPOTHESIS) }
        @static[key] = [label, body, hypotheses] unless hypotheses.empty?
        # Ruby runs `attr_reader`, `attr_writer`, the members of a Data or a
        # Struct, and their like in C, where a trace cannot be set. An attr
        # method says where it was written, so only its missing code tells.
        next @ledger.unwatched(label, "c") unless RubyVM::InstructionSequence.of(body)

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
          location = body.source_location
          at = location && "#{@config.place(location[0])}:#{location[1]}"
          @narrowing&.add(key, label, at, method.method_types, parameters)
          @untyped&.add(key, label, at, method.method_types, parameters)
          trace(key, body, Subject.new(label:, at:, parameters:, method:, checker:))
        else
          @ledger.unwatched(label, "unnamed")
        end
      end
    end

    # A method may replace elements before the checker runs at return.
    # Use one identity map per call, including for a frozen outer container
    # whose contents can still change. Do not invoke the caller's dup,
    # hash or eql? or turn a subclass or an interface into a plain copy.
    class Snapshot
      # A depth bound protects the stack; the shared slot budget also
      # bounds work on wide trees, even before sampling chooses a check.
      DEPTH = 8
      SLOTS = 400
      # Even a plain array can have a private singleton override of size.
      ARRAY_SIZE = Array.instance_method(:size) #: UnboundMethod
      HASH_SIZE = Hash.instance_method(:size) #: UnboundMethod

      # @rbs @copies: Hash[untyped, untyped]
      # @rbs @remaining: Integer

      #: () -> void
      def initialize
        @copies = {} #: Hash[untyped, untyped]
        @copies.compare_by_identity
        @remaining = SLOTS
      end

      #: (untyped value, ?Integer depth) -> untyped
      def capture(value, depth = DEPTH)
        return value unless Array === value || Hash === value
        existing = @copies[value]
        return existing if existing
        return value if depth.zero?

        klass = Shape::CLASS_OF.bind_call(value)
        return value unless Array.equal?(klass) || Hash.equal?(klass)
        return value unless SINGLETON_METHODS.bind_call(value).empty?

        # Retain the original shallow snapshot for large arguments, but
        # never duplicate large collections encountered inside them.
        size = (Array === value ? ARRAY_SIZE : HASH_SIZE).bind_call(value)
        descend = size <= @remaining
        return value if !descend && (depth < DEPTH || FROZEN.bind_call(value))

        if Array === value
          copy = [] #: Array[untyped]
          copy.replace(value)
        else
          copy = {} #: Hash[untyped, untyped]
          copy.replace(value)
        end
        @copies[value] = copy
        return copy if !descend || size.zero?

        @remaining -= size
        copies = @copies
        child_depth = depth - 1
        if Array === copy
          # Short arrays cost less to map than to scan separately for nested values.
          return copy if size > 8 && !copy.any?(Array) && !copy.any?(Hash)

          copy.map! do |item|
            next item unless Array === item || Hash === item

            copies[item] || capture(item, child_depth)
          end
        else
          copy.transform_values! do |item|
            next item unless Array === item || Hash === item

            copies[item] || capture(item, child_depth)
          end
        end
        copy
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
          snapshot = nil #: Snapshot?
          values = locals.map do |local|
            value = binding.local_variable_get(local)
            next value unless Array === value || Hash === value

            (snapshot ||= Snapshot.new).capture(value)
          end
          # In one push: an exception from outside can arrive between any two steps here.
          calls.push(key, values, fiber[RAISED].to_i, fiber[THROWN])
        elsif (start = calls.rindex { _1.equal?(key) })
          fiber[RESCUED] = nil if fiber[RESCUED].equal?(key)
          # A method let go while it ran leaves its call above this one.
          _, values, raised, thrown = calls.slice!(start..)
          result = tp.return_value
          # Asked of nil, never of the value: a BasicObject has no `nil?`,
          # and a raise here would be a raise in the watched code.
          left = nil.equal?(result) && (fiber[RAISED].to_i > raised || !thrown.equal?(fiber[THROWN]))
          returned(key, subject, values, result, left)
        end
      rescue Exception # rubocop:disable Lint/RescueException
        # An exception that a timeout, another thread, or a signal sends can
        # be raised here, in the trace's own code: at the end of a check it
        # waited for, or between two steps above. Ruby tells no trace of a
        # raise in a trace, and this one goes on through the watched methods
        # as any raise does, so it is counted as one.
        Tap.raised
        raise
      end
      tap.enable(target: body)
      @watched[key] = tap
      @ledger.watched(subject.label)
    rescue ArgumentError
      # An `attr_reader` says where it was written and still runs in C.
      @ledger.unwatched(subject.label, "c")
    end

    # `early` says the call left by a raise or a throw, and `result` is no return value.
    #: (untyped key, Subject subject, Array[untyped] values, untyped result, bool early) -> void
    def returned(key, subject, values, result, early)
      Thread.handle_interrupt(NOT_NOW) do
        Thread.current[BUSY] = true
        @ledger.called(subject.label)
        shape = [values.map { Shape.sampled(_1) }, early ? LEFT : Shape.sampled(result)]
        verdict = @lock.synchronize { @sampling.see(key, shape) }
        @ledger.count(:shapes) if verdict.fresh
        if verdict.check
          found = check(subject, values, result, early)
          unless found.empty?
            @lock.synchronize { @sampling.broke(key, shape) } if verdict.fresh
            site = nil #: [String?, String?]?
            found.each { |finding| @ledger.add(finding, early) { site ||= call_site } }
          end
        end
        @narrowing&.see(key, values, result, early) { |value, type| subject.checker.value(value, type) }
        if (untyped = @untyped)
          line = nil #: String?
          untyped.see(key, values.map { Shape.of(_1) }, early ? nil : Shape.of(result)) { line ||= call_site.compact.last }
        end
        if verdict.release
          @watched[key]&.disable
          @ledger.released(subject.label)
        end
      rescue SignalException, SystemExit, NoMemoryError
        raise
      rescue Exception => e # rubocop:disable Lint/RescueException
        @ledger.trouble(subject.label, e)
      ensure
        Thread.current[BUSY] = false
      end
    end

    # What the call broke, and nothing when it kept its signature.
    #: (Subject subject, Array[untyped] values, untyped result, bool early) -> Array[Finding]
    def check(subject, values, result, early)
      @ledger.count(:checks)
      errors = [] #: Array[untyped]
      readings(subject.parameters, values).each do |arguments|
        # Whether the caller gave a block is not seen, so a call passes when it passes either way.
        [true, false].each do |block_given|
          found = errors_of(subject, arguments, result, early, block_given)
          return KEPT if found.empty?

          # Of the readings that fail, the one that fails least is the likeliest call.
          errors = found if errors.empty? || found.size < errors.size
        end
      end
      errors.map { finding(subject, _1) }
    end

    # The line that made the call, and, when that line is checked code itself,
    # the first line of the project outside the checked code on the way to it:
    # the test or the script that started it. Read only for a call that broke
    # a signature, or gave an untyped place a new shape, so any other call pays
    # nothing for it.
    #: () -> [String?, String?]
    def call_site
      # Ruby's own `each` and its like sit between sigtap's frames and between the project's.
      frames = (caller_locations(1, STACK) || []).reject { _1.path.to_s.start_with?("<internal:") }
      # Below sigtap's own frames is the watched method, and below that its caller.
      frames = frames.drop_while { _1.path.to_s.start_with?(HERE) }.drop(1)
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
      trace = RBS::Test::CallTrace.new(method_name: subject.method.name, method_call: call, block_calls: [], block_given:)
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
        when :key then keywords[local] = value unless drop_nil && nil.equal?(value)
        when :keyrest then keywords.merge!(value)
        end
      end
      optional.pop while drop_nil && !optional.empty? && nil.equal?(optional.last)
      positional.concat(optional)
      keywords.empty? ? positional : positional << keywords
    end

    # A short prefix can hide the very element the checker rejected.
    # Use its bounded sample for findings only. Read a plain array so
    # reporting cannot run a subclass's iterator a second time.
    #: (Subject subject, untyped value) -> String
    def finding_shape(subject, value)
      return Shape.of(value) unless Array === value

      list = [] #: Array[untyped]
      list.replace(value)
      return Shape.of(list) if list.size <= Shape::PEEK

      sample = subject.checker.each_sample(list).to_a
      "Array[#{Shape.union(sample, Shape::DEPTH - 1)}]"
    end

    #: (Subject subject, untyped error) -> Finding
    def finding(subject, error)
      kind = KINDS.fetch(error.class)
      name = nil #: String?
      expected, given =
        case kind
        when "argument"
          name = argument_name(subject, error.param)
          [error.param.type.to_s, finding_shape(subject, error.value)]
        when "return" then [error.type.to_s, finding_shape(subject, error.value)]
        when "no overload" then [error.method_types.join(" | "), nil]
        else [error.method_type.to_s, nil]
        end
      Finding.new(method: subject.label, kind:, name:, expected:, given:, at: subject.at)
    end

    # The method's own name for the parameter the checker found wrong. The
    # checker hands back the signature's parameter, which has a name only
    # where the signature gives one, and two keywords of one type look the same.
    #: (Subject subject, untyped param) -> String?
    def argument_name(subject, param)
      # The checker finds no argument wrong in a method typed `(?)`.
      function = subject.method.defs.fetch(0).type.type #: RBS::Types::Function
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
