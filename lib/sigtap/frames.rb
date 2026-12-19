# frozen_string_literal: true
# rbs_inline: enabled

module Sigtap
  # Watches, for `--ivars`, whether code outside the project writes an
  # instance variable that the project's signatures type, on an object of a
  # class the project defines. A type of such a variable is derived from the
  # project's own writes, under the hypothesis that nothing else writes it:
  # each write seen here refutes that hypothesis, or is one of the writes the
  # hypothesis names as its own exceptions.
  #
  # Ruby tells a trace of no write of a variable, so the variables are
  # compared: each library frame whose self is such an object, a C call on it
  # (`instance_variable_set` among them) included, keeps the values at its
  # start, and what changed by its end is what it wrote. A project frame
  # inside it, a block the library yields to or the project's own writer it
  # calls, charges the library with what changed before it and starts the
  # count again where it returns: what the project writes is its own.
  class Frames
    # Library code: Rails's generated methods of a model stand on their own
    # hypothesis, a contract of Rails rather than a property of every gem.
    LIBRARY = "H_lib_ivar_frame" #: String
    GENERATED = "H_rails_generated" #: String

    # Generated methods live in modules Rails names after their kind.
    GENERATED_OWNER = /\b(?:Generated(?:Attribute|Association)Methods|GeneratedRelationMethods)\b/ #: Regexp

    # Writes that the hypothesis names as its own exceptions, by the method
    # that makes them, with the reason a report gives.
    MODELED = {
      ["ActionView::Base", :assign] => "a view takes its controller's variables",
      ["ActionView::Base", :_assign] => "a view takes its controller's variables",
      ["ActionController::Testing", :clear_instance_variables_between_requests] => "reset between requests",
      ["ActionController::Testing::Functional", :clear_instance_variables_between_requests] => "reset between requests"
    }.freeze #: Hash[[String, Symbol], String]

    # The owners of Ruby's own reflective methods: a write through one is
    # the write of the method that called it.
    REFLECTIVE = %w[Kernel BasicObject Object Module].freeze #: Array[String]

    # The value of a variable that is not set, apart from any value.
    UNSET = Object.new.freeze #: Object

    NAME_OF = Module.instance_method(:name) #: UnboundMethod
    CLASS_OF = Kernel.instance_method(:class) #: UnboundMethod
    GET = Kernel.instance_method(:instance_variable_get) #: UnboundMethod
    SET = Kernel.instance_method(:instance_variable_defined?) #: UnboundMethod
    METHOD = Kernel.instance_method(:method) #: UnboundMethod

    # The project frames between library frames are marked on the stack.
    MARK = :project #: Symbol

    # One library frame: its object, the variables, their values, where it
    # runs, and the method and its owner.
    Frame = Struct.new(:object, :names, :values, :where, :owner, :method_id)

    # @rbs @config: Config
    # @rbs @classes: Hash[Module, Array[Symbol]]
    # @rbs @watched: Hash[Module, Array[Symbol]?]
    # @rbs @stacks: Hash[Thread, Array[Frame | Symbol]]
    # @rbs @writes: Hash[[String, String, String, String], Integer]
    # @rbs @library: Hash[String, bool]
    # @rbs @trace: TracePoint
    # @rbs @busy: bool

    #: (Config config) -> void
    def initialize(config)
      @config = config
      classes = {} #: Hash[Module, Array[Symbol]]
      @classes = classes.compare_by_identity
      watched = {} #: Hash[Module, Array[Symbol]?]
      @watched = watched.compare_by_identity
      stacks = {} #: Hash[Thread, Array[Frame | Symbol]]
      @stacks = stacks.compare_by_identity
      @writes = Hash.new(0)
      @library = {} #: Hash[String, bool]
      @busy = false
      @trace = TracePoint.new(:call, :return, :b_call, :b_return, :c_call, :c_return) { |tp| seen(tp) }
    end

    # A class of the project whose signatures type some of its variables.
    #: (Module klass, Array[Symbol] names) -> void
    def class_ended(klass, names)
      return if names.empty?

      @classes[klass] = names
      @watched.clear
      @trace.enable unless @trace.enabled?
    end

    # Each write, or modeled exception, once with how many times it was seen.
    #: () -> Array[Hash[String, untyped]]
    def rows
      @trace.disable
      @writes.map do |(hypothesis, reason, subject, by), count|
        if reason.empty?
          { "written" => { "hypothesis" => hypothesis, "subject" => subject, "by" => by, "count" => count } }
        else
          { "modeled" => { "reason" => reason, "subject" => subject, "by" => by, "count" => count } }
        end
      end
    end

    private

    # A trace never raises into the watched code, and never runs inside
    # itself: what it calls on a watched object would be a frame of its own.
    #: (TracePoint tp) -> void
    def seen(tp)
      return if @busy

      @busy = true
      Thread.handle_interrupt(Tap::NOT_NOW) { step(tp) }
    rescue SignalException, SystemExit, NoMemoryError
      raise
    rescue Exception # rubocop:disable Lint/RescueException
      nil
    ensure
      @busy = false
    end

    #: (TracePoint tp) -> void
    def step(tp)
      event = tp.event
      opening = event == :call || event == :b_call || event == :c_call
      path = tp.path
      object = tp.self
      names = library?(path) ? names_of(CLASS_OF.bind_call(object)) : nil
      # A C method the project defines, such as its own attr_writer, runs
      # with its caller's path; where it was defined says whose it is.
      if names && (event == :c_call || event == :c_return)
        at = METHOD.bind_call(object, tp.method_id).source_location
        path = at[0] if at
      end
      stack = (@stacks[Thread.current] ||= [])
      if library?(path)
        return unless names

        if opening
          owner = tp.defined_class
          stack << Frame.new(object, names, values(object, names), "#{@config.place(path)}:#{tp.lineno}", owner && NAME_OF.bind_call(owner), tp.method_id)
        elsif (top = stack.last).is_a?(Frame) && top.object.equal?(object)
          stack.pop
          charge(top, since_project(stack))
        end
      elsif opening
        open = since_project(stack)
        open.each_with_index { |frame, i| charge(frame, open.take(i)) }
        stack << MARK
      else
        while (gone = stack.pop) && !gone.equal?(MARK); end
        since_project(stack).each { _1.values = values(_1.object, _1.names) }
      end
    end

    # The library frames opened since the innermost project frame.
    #: (Array[Frame | Symbol] stack) -> Array[Frame]
    def since_project(stack)
      start = stack.rindex(MARK)
      frames = start ? stack.drop(start + 1) : stack
      frames.filter_map { _1 if _1.is_a?(Frame) }
    end

    # What a frame changed is the write of the library method it runs in:
    # a reflective C method such as instance_variable_set is charged to the
    # library method around it that called it, on the same object. A write
    # inside a modeled method is modeled.
    #: (Frame frame, Array[Frame] outer) -> void
    def charge(frame, outer)
      now = values(frame.object, frame.names)
      frame.names.each_with_index do |name, i|
        next if frame.values[i].equal?(now[i])

        chain = (outer + [frame]).reverse.select { _1.object.equal?(frame.object) }
        author = chain.find { !REFLECTIVE.include?(_1.owner) } || frame
        subject = "#{NAME_OF.bind_call(CLASS_OF.bind_call(frame.object)) || "an anonymous class"} #{name}"
        by = "#{author.where} (#{author.owner || "?"}##{author.method_id})"
        reason = chain.lazy.filter_map { MODELED[[_1.owner.to_s, _1.method_id]] }.first || ""
        hypothesis = author.owner.to_s.match?(GENERATED_OWNER) ? GENERATED : LIBRARY
        @writes[[hypothesis, reason, subject, by]] += 1
        # The frames around it on the object saw this write already, unless
        # they wrote the variable before this frame began.
        chain.each { _1.values[i] = now[i] if !_1.equal?(frame) && _1.values[i].equal?(frame.values[i]) }
      end
      frame.values = now
    end

    #: (untyped object, Array[Symbol] names) -> Array[untyped]
    def values(object, names) = names.map { SET.bind_call(object, _1) ? GET.bind_call(object, _1) : UNSET }

    # The typed variables of a class: those of each project class it descends from.
    #: (Module klass) -> Array[Symbol]?
    def names_of(klass)
      @watched.fetch(klass) do
        found = klass.ancestors.flat_map { @classes[_1] || [] }.uniq
        @watched[klass] = found.empty? ? nil : found
      end
    end

    # Code outside the project, or a gem the project's bundle keeps inside it.
    #: (String path) -> bool
    def library?(path)
      @library.fetch(path) do
        # A string an eval ran is named after the file that ran it, and one
        # with no file is taken as a library's: as the project's, a write
        # it made would pass unseen.
        inner = path[/\A\(eval at (.+):\d+\)\z/, 1]
        next @library[path] = true if path.start_with?("(eval") && !inner

        full = File.expand_path(inner || path, @config.root)
        @library[path] = !full.start_with?(File.join(@config.root, "")) || Gem.path.any? { full.start_with?(File.join(_1, "")) } || full.start_with?(Config::OWN)
      end
    end
  end
end
