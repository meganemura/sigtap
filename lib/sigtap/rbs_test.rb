# frozen_string_literal: true
# rbs_inline: enabled

require "pathname"
require "rbs"
require "rbs/test"

module Sigtap
  # The one file that touches RBS::Test, whose tester, hook, and call record
  # are not a public API. RBS::Test wraps each method of a class that has a
  # signature and hands each finished call to a tester. This file starts that
  # wrapping for the watched classes and takes the tester's place: it never
  # raises into the watched code.
  class RbsTest
    NAME_OF = Module.instance_method(:name) #: UnboundMethod
    # How many elements of a collection RBS::Test looks at, its own default.
    COLLECTION_SAMPLE = 100

    KINDS = {
      RBS::Test::Errors::ArgumentTypeError => "argument",
      RBS::Test::Errors::BlockArgumentTypeError => "block argument",
      RBS::Test::Errors::ReturnTypeError => "return",
      RBS::Test::Errors::BlockReturnTypeError => "block return",
      RBS::Test::Errors::ArgumentError => "arguments",
      RBS::Test::Errors::BlockArgumentError => "block arguments",
      RBS::Test::Errors::UnexpectedBlockError => "unexpected block",
      RBS::Test::Errors::MissingBlockError => "missing block",
      RBS::Test::Errors::UnresolvedOverloadingError => "no overload"
    }.freeze #: Hash[Class, String]

    # Takes RBS::Test's place at the end of each wrapped call.
    module Tap
      #: (untyped receiver, untyped trace) -> void
      def call(receiver, trace)
        RbsTest.current&.observe(self, trace)
      end
    end

    # The one watcher of the process, which the tap hands each call to.
    #: () -> RbsTest?
    def self.current = @current

    #: (RbsTest watcher) -> void
    def self.current=(watcher)
      @current = watcher
    end

    #: (Config config, Ledger ledger) -> RbsTest
    def self.start(config, ledger)
      watcher = new(config, ledger)
      self.current = watcher
      RBS::Test::Tester::MethodCallTester.prepend(Tap)
      watcher.watch_new_classes
      watcher
    end

    #: (Config config, Ledger ledger) -> void
    def initialize(config, ledger)
      @config = config
      @ledger = ledger
      @sampling = Sampling.parse(config.sample)
      @lock = Mutex.new
      @wrapped = Set.new #: Set[Module]
      RBS.logger_level = Logger::FATAL
      @env = load_signatures
      @tester = RBS::Test::Tester.new(env: @env) if @env
    end

    # A class gets its wrappers when its body ends, as RBS::Test's own setup does.
    #: () -> void
    def watch_new_classes
      TracePoint.trace(:end) { |tp| class_ended(tp.self, tp.path) }
    end

    #: (Module klass, String? path) -> void
    def class_ended(klass, path)
      wrap(klass, path) if @tester
    end

    #: (untyped tester, untyped trace) -> void
    def observe(tester, trace)
      owner = tester.self_class
      name = trace.method_name
      @ledger.count(:calls)
      verdict = @lock.synchronize { @sampling.see([owner, name], call_shape(trace)) }
      check(tester, trace) if verdict.check
      release(owner, name) if verdict.release
    rescue Exception => e # rubocop:disable Lint/RescueException
      @ledger.trouble(method_label(tester, trace.method_name), e)
    end

    private

    #: () -> RBS::Environment?
    def load_signatures
      loader = RBS::EnvironmentLoader.new
      @config.scope.libraries.each { loader.add(library: _1, version: nil) }
      @config.signature_dirs.each { loader.add(path: Pathname(_1)) }
      RBS::Environment.from_loader(loader).resolve_type_names
    rescue StandardError, RBS::BaseError => e
      @ledger.trouble("signatures", e)
      nil
    end

    #: (Module klass, String? path) -> void
    def wrap(klass, path)
      name = NAME_OF.bind_call(klass) or return
      return unless @config.watch_class?(name, path)
      return unless @env.module_name?(RBS::TypeName.parse("::#{name}"))
      # RBS::Test asks the class for its name, and a class that defines its own `name` answers something else.
      raise "#{name} defines its own `name`, which RBS::Test calls" unless klass.method(:name).owner == Module

      none = [] #: Array[String]
      @tester.install!(klass, sample_size: COLLECTION_SAMPLE, unchecked_classes: none)
      @ledger.count(:classes) if @wrapped.add?(klass)
      release_skipped(klass, name)
    rescue Exception => e # rubocop:disable Lint/RescueException
      @ledger.trouble(name || klass.inspect, e)
    end

    #: (Module klass, String name) -> void
    def release_skipped(klass, name)
      @config.skips.each do |skip|
        release(klass, skip.delete_prefix("#{name}#").to_sym) if skip.start_with?("#{name}#")
        release(klass.singleton_class, skip.delete_prefix("#{name}.").to_sym) if skip.start_with?("#{name}.")
      end
    end

    #: (untyped tester, untyped trace) -> void
    def check(tester, trace)
      @ledger.count(:checks)
      method = tester.definition.methods[trace.method_name] or return
      errors = [] #: Array[untyped]
      tester.check.overloaded_call(method, trace.method_name, trace, errors: errors).each do |error|
        @ledger.add(finding(method_label(tester, trace.method_name), error))
      end
    end

    #: (String method, untyped error) -> Finding
    def finding(method, error)
      kind = KINDS.fetch(error.class)
      case kind
      when "argument", "block argument"
        Finding.new(method:, kind:, expected: error.param.type.to_s, given: Shape.of(error.value))
      when "return", "block return"
        Finding.new(method:, kind:, expected: error.type.to_s, given: Shape.of(error.value))
      when "no overload"
        Finding.new(method:, kind:, expected: error.method_types.join(" | "), given: nil)
      else
        Finding.new(method:, kind:, expected: error.method_type.to_s, given: nil)
      end
    end

    #: (untyped tester, Symbol name) -> String
    def method_label(tester, name)
      owner = tester.self_class
      tester.kind == :singleton ? "#{NAME_OF.bind_call(owner.attached_object)}.#{name}" : "#{NAME_OF.bind_call(owner)}##{name}"
    end

    #: (untyped trace) -> untyped
    def call_shape(trace)
      call = trace.method_call
      [call.arguments.map { Shape.of(_1) }, call.exit_type == :return ? Shape.of(call.exit_value) : call.exit_type, trace.block_given]
    end

    # Puts the method back as it was before RBS::Test wrapped it, so later
    # calls cost nothing and add no frame to the stack.
    #: (Module owner, Symbol name) -> void
    def release(owner, name)
      operator = RBS::Test::Hook::OPERATORS[name]
      stem, mark = operator ? ["#{operator}__", ""] : [name.to_s.sub(/[?!=]\z/, ""), name.to_s[/[?!=]\z/].to_s]
      original = /\A#{Regexp.escape(stem)}__without__RBS_TEST_[0-9a-f_]+#{Regexp.escape(mark)}\z/
      unwrapped = (owner.instance_methods(false) + owner.private_instance_methods(false)).find { original.match?(_1.to_s) } or return
      visibility = owner.private_method_defined?(name) ? :private : owner.protected_method_defined?(name) ? :protected : :public
      owner.send(:alias_method, name, unwrapped)
      owner.send(visibility, name)
      @ledger.count(:released)
    end
  end
end
