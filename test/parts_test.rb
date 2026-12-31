# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "sigtap"
require "sigtap/signatures"
require "sigtap/tap"
require "rbs/test"

class PartsTest < Minitest::Test
  def test_shapes_do_not_dispatch_to_collection_overrides
    list = Class.new(Array) do
      def empty? = raise
      def first(*) = raise
    end.new
    map = Class.new(Hash) do
      def each(*) = raise
      def each_pair(*) = raise
      def first(*) = raise
    end.new
    map[:id] = 1
    list << map
    assert_equal "Array[Hash[Symbol, Integer]]", Sigtap::Shape.of(list)
    assert_equal "Hash[Symbol, Integer]", Sigtap::Shape.of(map)
  end

  def test_a_shape_names_classes_and_never_values
    assert_equal "nil", Sigtap::Shape.of(nil)
    assert_equal "bool", Sigtap::Shape.of(false)
    assert_equal "Array[String | Integer]", Sigtap::Shape.of(["a", 1, "b", :never_seen])
    assert_equal "Hash[Symbol, Array[Integer]]", Sigtap::Shape.of({ a: [1] })
    assert_equal "Array[Array[Array]]", Sigtap::Shape.of([[[[1]]]])
    assert_equal "BasicObject", Sigtap::Shape.of(BasicObject.new)
    assert_equal "(anonymous class)", Sigtap::Shape.of(Class.new.new)
  end

  def test_a_snapshot_preserves_cycles_and_sharing_across_arguments
    shared = [7]
    node = { row: shared, second: shared }
    shared << node
    snapshot = Sigtap::Tap::Snapshot.new
    copy = snapshot.capture(node)
    refute_same node, copy
    refute_same shared, copy[:row]
    assert_same copy[:row], copy[:second]
    assert_same copy[:row], snapshot.capture(shared)
    assert_same copy, copy[:row].last
    shared.clear
    assert_equal 7, copy[:row].first
  end

  def test_repeated_references_use_the_snapshot_budget_only_once
    snapshot = Sigtap::Tap::Snapshot.new
    shared = [7]
    rows = Array.new(100, shared)
    saved = snapshot.capture(rows)
    # Leave just enough space to snapshot the final nested array.
    tail = Array.new(Sigtap::Tap::Snapshot::SLOTS - rows.size - shared.size - 1, 1)
    tail[-1] = [2]
    copy = snapshot.capture(tail)
    shared.clear
    tail.last.clear
    assert_equal [7], saved.first
    assert saved.all? { |row| row.equal?(saved.first) }
    assert_equal [2], copy.last
  end

  def test_a_snapshot_keeps_special_types_and_does_not_run_user_copy_or_key_methods
    tagged = []
    def tagged.dup = raise("dup")
    def tagged.tag = :ok
    batch = Class.new(Array).new
    hidden = [1]
    class << hidden
      private

      def size = raise("size")
    end
    key = Object.new
    table = { key => [1] }
    def key.hash = raise("hash")
    def key.eql?(_) = raise("eql?")

    copy = Sigtap::Tap::Snapshot.new.capture([tagged, batch, table, hidden])
    assert_equal [1], copy[3]
    assert_same tagged, copy[0]
    assert_same batch, copy[1]
    assert_same key, copy[2].keys.first
    refute_same table.values.first, copy[2].values.first
  end

  def test_snapshot_work_is_bounded_for_deep_and_wide_inputs
    snapshot = Sigtap::Tap::Snapshot
    deep = snapshot::DEPTH.times.reduce([1]) { |inner, _| [inner] }
    saved = snapshot.new.capture(deep)
    snapshot::DEPTH.times do
      refute_same deep, saved
      deep = deep.first
      saved = saved.first
    end
    assert_same deep, saved

    shared = [7]
    wide = Array.new(snapshot::SLOTS + 1, shared)
    copy = snapshot.new.capture(wide)
    refute_same wide, copy
    assert_same shared, copy.first
    # Each half fits separately, so this also checks the shared budget.
    half = Array.new(snapshot::SLOTS / 2, 1)
    second = half.dup
    pair = snapshot.new.capture([half, second])
    refute_same half, pair.first
    assert_same second, pair.last
  end

  def test_sampling_tells_symbols_and_booleans_apart_by_value_and_the_rest_by_class
    assert_equal [:asc, :desc, true, false], [:asc, :desc, true, false].map { Sigtap::Shape.sampled(_1) }
    assert_equal [String, Integer, nil, "Array[Symbol]"], ["a", 1, nil, [:asc]].map { Sigtap::Shape.sampled(_1) }
  end

  def test_an_empty_collection_names_no_element
    assert_equal "Array", Sigtap::Shape.of([])
    assert_equal "Hash", Sigtap::Shape.of({})
  end

  def test_same_line_definitions_keep_only_shared_non_nil_defaults
    Dir.mktmpdir do |dir|
      path = File.join(dir, "notes.rb")
      File.write(path, <<~RUBY)
        class Notes
          def note(tag: nil, n: 1) = tag; def self.note(tag: false, n: 1) = tag
        end
      RUBY
      scope = Module.new
      scope.module_eval(File.read(path), path, 1)
      defaults = Sigtap::Defaults.new
      assert_equal [:n], defaults.never_nil(scope::Notes.instance_method(:note))
      assert_equal [:n], defaults.never_nil(scope::Notes.singleton_class.instance_method(:note))
    end
  end

  def test_defaults_written_as_a_value_are_never_nil
    Dir.mktmpdir do |dir|
      path = File.join(dir, "m.rb")
      File.write(path, <<~RUBY)
        class M
          def call(a, b = nil, c = 1, d = other, e: false, f: nil, g: [])
          end
        end
      RUBY
      load path

      assert_equal %i[c e g], Sigtap::Defaults.new.never_nil(M.instance_method(:call))
    ensure
      Object.send(:remove_const, :M) if Object.const_defined?(:M)
    end
  end

  def test_a_list_that_holds_itself_has_a_shape
    list = []
    list << list

    assert_equal "Array[Array[Array]]", Sigtap::Shape.of(list)
  end

  def test_new_shapes_checks_each_shape_once_and_lets_go_after_quiet_calls
    sampling = Sigtap::Sampling.parse("shapes:2")
    verdicts = [:a, :a, :b, :b, :b, :b].map { sampling.see(:method, _1) }

    assert_equal [true, false, true, false, false, false], verdicts.map(&:check)
    assert_equal [false, false, false, false, true, false], verdicts.map(&:release)
  end

  def test_the_default_lets_a_method_go_only_after_ten_thousand_quiet_calls
    sampling = Sigtap::Sampling.parse(Sigtap::Sampling::DEFAULT)
    sampling.see(:method, :a)
    verdicts = Array.new(10_000) { sampling.see(:method, :a) }

    assert(verdicts[0...-1].none?(&:release))
    assert verdicts.last.release
  end

  def test_shapes_with_no_number_never_lets_go
    sampling = Sigtap::Sampling.parse("shapes")

    assert(Array.new(20_000) { sampling.see(:method, :a) }.none?(&:release))
  end

  def test_only_the_first_call_of_a_shape_is_new
    sampling = Sigtap::Sampling.parse("shapes")

    assert_equal [true, false, true, false], %i[a a b a].map { sampling.see(:method, _1).fresh }
    assert_equal [false, false], Array.new(2) { Sigtap::Sampling.parse("all").see(:method, :a).fresh }
  end

  def test_a_shape_that_broke_is_checked_on_every_call_and_the_others_once
    sampling = Sigtap::Sampling.parse("shapes:3")

    assert sampling.see(:method, :a).check
    sampling.broke(:method, :a)
    verdicts = %i[b a b a].map { sampling.see(:method, _1) }

    assert_equal [true, true, false, true], verdicts.map(&:check)
    assert_equal [false, false, false, true], verdicts.map(&:release)
  end

  def test_a_ledger_asks_only_the_first_calls_of_a_finding_where_they_came_from
    Dir.mktmpdir do |dir|
      ledger = Sigtap::Ledger.new(dir)
      finding = Sigtap::Finding.new(method: "M#m", kind: "return", name: nil, expected: "::String", given: "nil", at: nil)
      asked = 0
      20.times { |turn| ledger.add(finding) { asked += 1 and ["m.rb:#{turn}", nil] } }
      ledger.write
      row = JSON.parse(File.readlines(Dir[File.join(dir, "*.jsonl")].first).first).fetch("finding")

      assert_equal Sigtap::Ledger::ASKED, asked
      assert_equal [20, %w[m.rb:0 m.rb:1 m.rb:2]], row.values_at("count", "from")
    end
  end

  # A wrong value that every call raised for is one the code did not take. One call that returned makes it a finding.
  def test_a_report_takes_a_value_no_call_returned_from_for_refused_and_not_for_a_finding
    Dir.mktmpdir do |dir|
      ledger = Sigtap::Ledger.new(dir)
      refused = Sigtap::Finding.new(method: "M.only", kind: "argument", name: "a", expected: "::String", given: "nil", at: "m.rb:1")
      taken = Sigtap::Finding.new(method: "M.some", kind: "argument", name: "a", expected: "::String", given: "nil", at: "m.rb:5")
      2.times { ledger.add(refused, true) { ["t.rb:1", nil] } }
      ledger.add(taken, true) { ["t.rb:2", nil] }
      ledger.add(taken, false) { ["t.rb:3", nil] }
      ledger.write
      report = Sigtap::Report.read([dir])

      assert_equal <<~TEXT, report.to_text
        M.some: argument a expected ::String, given nil (2 calls, 1 did not return)
          at m.rb:5, called from t.rb:2, t.rb:3
        refused: M.only: argument a expected ::String, given nil (2 calls, none returned)
          at m.rb:1, called from t.rb:1
        1 finding: 0 methods of 0 classes watched in 1 process, 0 calls
      TEXT
      refute_predicate report, :clean?
    end
  end

  def test_a_report_with_refused_values_only_is_clean
    Dir.mktmpdir do |dir|
      ledger = Sigtap::Ledger.new(dir)
      ledger.add(Sigtap::Finding.new(method: "M.only", kind: "argument", name: "a", expected: "::String", given: "nil", at: nil), true) { [nil, nil] }
      ledger.write

      assert_predicate Sigtap::Report.read([dir]), :clean?
    end
  end

  def test_a_rest_parameter_stops_both_reports_from_guessing_later_positions
    parameters = [%i[rest items], %i[req last]]
    optional = RBS::Parser.parse_method_type("(String? first, Integer? last) -> void")
    untyped = RBS::Parser.parse_method_type("(untyped first, untyped last) -> void")

    refute Sigtap::Narrowing.new.add(:m, "M.m", nil, [optional], parameters)
    refute Sigtap::Untyped.new.add(:m, "M.m", nil, [untyped], parameters)
  end

  def test_a_plan_published_by_another_process_is_not_replaced
    Dir.mktmpdir do |dir|
      path = File.join(dir, Sigtap::Plan::FILE)
      Sigtap::Plan.write(dir, { "trouble" => "first" })
      assert_raises(Errno::EEXIST) { Sigtap::Plan.write(dir, {}) }
      assert_equal "first", JSON.parse(File.read(path)).fetch("trouble")
      assert_equal [Sigtap::Plan::FILE], Dir.children(dir)
    end
  end

  def test_an_invalid_byte_in_a_trouble_does_not_lose_the_process_findings
    Dir.mktmpdir do |dir|
      ledger = Sigtap::Ledger.new(dir)
      finding = Sigtap::Finding.new(method: "M#m", kind: "return", name: nil, expected: "::String", given: "nil", at: nil)
      ledger.add(finding) { [nil, nil] }
      ledger.trouble("A", RuntimeError.new("bad \xff".b))
      ledger.trouble("B", RuntimeError.new("bad \xff\nmore"))
      ledger.trouble("C", RuntimeError.new("café".encode("ISO-8859-1")))
      ledger.write
      report = Sigtap::Report.read([dir])
      assert_equal 1, report.rows.size
      assert_equal [["A", "RuntimeError: bad �"], ["B", "RuntimeError: bad �"], ["C", "RuntimeError: café"]], report.troubles
    end
  end

  def test_an_exception_can_override_message_and_return_a_non_string
    { nil => "", 42 => "42", "  first line  \nsecond line" => "first line" }.each do |message, expected|
      error = StandardError.new
      error.define_singleton_method(:message) { message }

      assert_equal "StandardError: #{expected}", Sigtap::Ledger.describe(error)
    end
  end

  def test_narrowing_takes_a_union_inside_an_optional_apart
    narrowing = Sigtap::Narrowing.new
    method_types = [RBS::Parser.parse_method_type("(?(String | Integer)? a) -> void")]
    assert narrowing.add(:m, "M.m", "m.rb:1", method_types, [%i[opt a]])

    narrowing.see(:m, ["tea"], nil, false) { |value, type| type.to_s == value.class.name }

    assert_equal(
      [{ "narrow" => { "method" => "M.m", "where" => "argument a", "declared" => "(String | Integer)?", "unseen" => %w[Integer nil],
                       "calls" => 1, "left" => 0, "at" => "m.rb:1" } }],
      narrowing.rows
    )
  end

  def test_a_forked_child_that_made_no_call_writes_none_of_its_parent_s
    narrowing = Sigtap::Narrowing.new
    narrowing.add(:m, "M.m", "m.rb:1", [RBS::Parser.parse_method_type("(String? a) -> void")], [%i[req a]])
    narrowing.see(:m, ["tea"], nil, false) { |value, type| type.to_s == value.class.name }
    reader, writer = IO.pipe
    child = fork do
      writer.write(JSON.generate(narrowing.rows))
      exit!(0)
    end
    writer.close
    Process.wait(child)

    assert_equal "[]", reader.read
    assert_equal 1, narrowing.rows.size
  end

  # A test of an app's own fork handling stubs Process.pid in the watched process.
  def test_a_stubbed_process_id_drops_nothing_a_process_saw
    Dir.mktmpdir do |dir|
      ledger = Sigtap::Ledger.new(dir)
      ledger.called("M.before")
      actual = Process.method(:pid)
      begin
        Process.define_singleton_method(:pid) { -1 }
        ledger.called("M.stubbed")
      ensure
        Process.define_singleton_method(:pid, actual)
      end
      ledger.called("M.after")
      ledger.write
      rows = Dir[File.join(dir, "*.jsonl")].flat_map { |path| File.readlines(path).map { JSON.parse(_1) } }

      assert_equal({ "M.before" => 1, "M.stubbed" => 1, "M.after" => 1 }, rows.find { _1.key?("called") }.fetch("called"))
    end
  end

  def test_an_untyped_place_keeps_six_shapes_and_no_return_of_a_call_that_left
    untyped = Sigtap::Untyped.new
    method_types = [RBS::Parser.parse_method_type("(untyped a, Array[untyped] b, ?untyped? c, d: untyped) -> untyped")]
    parameters = [%i[req a], %i[req b], %i[opt c], %i[keyreq d]]
    assert untyped.add(:m, "M.m", "m.rb:1", method_types, parameters)

    asked = 0
    %w[H G F E D C B].each { |shape| untyped.see(:m, [shape, "Array", "nil", "nil"], "Integer") { "t.rb:#{asked += 1}" } }
    untyped.see(:m, %w[C Array nil nil], nil) { flunk "a shape already seen asks for no line" }
    lines = { "H" => [1, "t.rb:1"], "G" => [1, "t.rb:4"], "F" => [1, "t.rb:5"], "E" => [1, "t.rb:6"], "D" => [1, "t.rb:7"], "C" => [2, "t.rb:8"] }

    assert_equal(
      [{ "untyped" => { "method" => "M.m", "where" => "argument a", "given" => %w[C D E F G H ...], "calls" => 8, "at" => "m.rb:1", "seen" => lines } },
       { "untyped" => { "method" => "M.m", "where" => "argument d", "given" => %w[nil], "calls" => 8, "at" => "m.rb:1", "seen" => { "nil" => [8, "t.rb:2"] } } },
       { "untyped" => { "method" => "M.m", "where" => "return", "given" => %w[Integer], "calls" => 7, "at" => "m.rb:1", "seen" => { "Integer" => [7, "t.rb:3"] } } }],
      untyped.rows
    )
  end

  def test_a_method_with_no_untyped_place_or_with_overloads_is_not_kept
    untyped = Sigtap::Untyped.new
    one = RBS::Parser.parse_method_type("(untyped a) -> untyped")

    refute untyped.add(:typed, "M.typed", nil, [RBS::Parser.parse_method_type("(Integer a) -> untyped?")], [%i[req a]])
    refute untyped.add(:overloaded, "M.overloaded", nil, [one, one], [%i[req a]])
    assert untyped.add(:quiet, "M.quiet", nil, [one], [%i[req a]])
    assert_empty untyped.rows
  end

  def test_a_report_unites_the_shapes_of_an_untyped_place_and_cuts_them_to_six
    Dir.mktmpdir do |dir|
      [[%w[A B C D E], 2], [%w[C F G], 3]].each_with_index do |(given, calls), turn|
        row = { "untyped" => { "method" => "M.m", "where" => "argument a", "given" => given, "calls" => calls, "at" => "m.rb:1",
                                 "seen" => given.to_h { |shape| [shape, [1, "t.rb:#{turn}"]] } } }
        File.write(File.join(dir, "#{turn}.jsonl"), "#{JSON.generate(row)}\n")
      end
      report = Sigtap::Report.read([dir])

      seen = { "A" => [1, "t.rb:0"], "B" => [1, "t.rb:0"], "C" => [2, "t.rb:0"], "D" => [1, "t.rb:0"], "E" => [1, "t.rb:0"], "F" => [1, "t.rb:1"] }
      assert_equal [Sigtap::Report::UntypedPlace.new(method: "M.m", where: "argument a", given: %w[A B C D E F ...], calls: 5, at: "m.rb:1", seen:)], report.untyped
      assert report.clean?
      assert_equal "untyped: M.m: argument a, calls gave A, B, C, D, E, F, ... (5 calls) at m.rb:1\n", report.to_text.lines.first
    end
  end

  def test_a_steepfile_is_read_without_steep
    Dir.mktmpdir do |root|
      File.write(File.join(root, "Steepfile"), <<~RUBY)
        target :lib do
          signature "sig", "sig-deps"
          check "lib"
          check "app"
          library "json",
                  "pathname"
        end
      RUBY

      assert_equal(
        Sigtap::Steepfile::Scope.new(signatures: %w[sig sig-deps], checked: %w[lib app], libraries: %w[json pathname]),
        Sigtap::Steepfile.read(root)
      )
    end
  end

  def test_no_steepfile_means_sig_and_lib
    Dir.mktmpdir { assert_equal Sigtap::Steepfile::DEFAULT, Sigtap::Steepfile.read(_1) }
  end

  FIXTURES = File.expand_path("fixtures", __dir__)
  SAMPLES = [nil, true, 7, 1.5, "tea", :tea, [1, 2], %w[a b], [], { a: 1 }, { "a" => 1 }, (1..3), proc { 1 }, Object.new, String].freeze

  def plan_of(fixture) = Sigtap::Signatures.plan(Sigtap::Config.from_env({ "SIGTAP_ROOT" => File.join(FIXTURES, fixture) }))

  def test_class_checks_follow_a_replaced_constant_without_running_an_autoload
    scope = Module.new
    self.class.const_set(:ChangingScope, scope)
    type = RBS::Parser.parse_type("::PartsTest::ChangingScope::Item")
    check = checker(nil, Sigtap::Tap::Checker)
    first = scope.const_set(:Item, Class.new).new
    assert check.value(first, type)

    scope.send(:remove_const, :Item)
    refute check.value(first, type)
    second = scope.const_set(:Item, Class.new).new
    refute check.value(first, type)
    assert check.value(second, type)

    scope.send(:remove_const, :Item)
    scope.autoload(:Item, "sigtap_should_not_load_this")
    refute check.value(second, type)
    assert_equal "sigtap_should_not_load_this", scope.autoload?(:Item)
  ensure
    self.class.send(:remove_const, :ChangingScope)
  end

  def test_class_checks_do_not_dispatch_to_the_namespace
    scope = Module.new
    self.class.const_set(:Shelf, scope)
    type = RBS::Parser.parse_type("::PartsTest::Shelf::Item")
    check = checker(nil, Sigtap::Tap::Checker)
    item = scope.const_set(:Item, Class.new).new
    assert check.value(item, type)

    def scope.const_get(*) = Integer
    assert check.value(item, type)
    refute check.value(42, type)
    def scope.const_defined?(*) = raise("unexpected lookup")
    def scope.autoload?(*) = raise("unexpected lookup")
    assert check.value(item, type)
  ensure
    self.class.send(:remove_const, :Shelf)
  end

  def checker(builder, implementation = RBS::Test::TypeCheck)
    context = if defined?(RBS::Test::TypeCheck::InstanceContext)
                { context: RBS::Test::TypeCheck::InstanceContext.of(Object.new) }
              else
                { self_class: Object }
              end
    implementation.new(**context, builder:, sample_size: 100, unchecked_classes: [])
  end

  def verdict(checker, value, type)
    [:ok, checker.value(value, type)]
  rescue StandardError, RBS::BaseError => e
    [:raised, e.class]
  end

  # The plan stands in for the signatures: its small environment tells every
  # value the full one does, and it holds the methods a process would have
  # taken from the full definitions.
  def test_a_plan_checks_a_value_as_the_full_signatures_do
    fixtures = Dir.children(FIXTURES).sort.select { File.directory?(File.join(FIXTURES, _1, "sig")) }
    loaded = fixtures.reject { plan_of(_1).key?("trouble") }
    assert_equal fixtures - ["stubless"], loaded

    loaded.each do |fixture|
      config = Sigtap::Config.from_env({ "SIGTAP_ROOT" => File.join(FIXTURES, fixture) })
      loader = RBS::EnvironmentLoader.new
      config.scope.libraries.each { loader.add(library: _1, version: nil) }
      config.signature_dirs.each { loader.add(path: Pathname(_1)) }
      full = RBS::DefinitionBuilder.new(env: RBS::Environment.from_loader(loader).resolve_type_names)
      document = plan_of(fixture)
      plan = Sigtap::Plan.new(document)
      real = checker(full)
      small = checker(plan.builder)

      document.fetch("classes").each_key do |name|
        type_name = RBS::TypeName.parse("::#{name}")
        { "instance" => :build_instance, "singleton" => :build_singleton }.each do |kind, build|
          definition = begin
            full.public_send(build, type_name).tap do |built|
              # Since rbs 4.3, building alone can leave unresolved names.
              built.each_type { full.validate_type_presence(_1) }
            end
          rescue RBS::BaseError
            nil
          end
          signatures = plan.signatures(name, kind)
          if definition
            taken = definition.methods.select { |_, method| method.implemented_in == type_name }.keys
            assert_equal taken.sort, signatures.keys.sort, "#{fixture}: #{name} #{kind}"
          else
            assert plan.trouble_of(name), "#{fixture}: #{name}"
          end

          signatures.each_value do |signature|
            signature.method_types.each do |method_type|
              function = method_type.type
              next unless function.is_a?(RBS::Types::Function)

              types = [function.return_type]
              function.each_param { types << _1.type }
              types.product(SAMPLES).each do |type, value|
                assert_equal verdict(real, value, type), verdict(small, value, type), "#{fixture}: #{name} #{signature.name}: #{type} for #{value.inspect}"
              end
            end
          end
        end
      end
    end
  end

  def test_a_plan_reads_back_what_was_written
    Dir.mktmpdir do |dir|
      document = plan_of("kinds")
      Sigtap::Plan.write(dir, document)
      written = Sigtap::Plan.new(document)
      read = Sigtap::Plan.read(dir)

      assert_equal %w[Kinds Kinds::Box Kinds::Crate Kinds::Shelf], read.declared
      assert_equal({ "" => %i[Kinds], "Kinds" => %i[Box Crate Shelf] }, read.nested)
      document.fetch("classes").each_key do |name|
        %w[instance singleton].each { assert_equal written.signatures(name, _1), read.signatures(name, _1) }
      end
      # A `new` made from `initialize` keeps the variance of the class's parameter.
      assert_equal ["[out T] (T item, ?::Integer count) -> ::Kinds::Crate[T]"], read.signatures("Kinds::Crate", "singleton").fetch(:new).method_types.map(&:to_s)
      assert_equal [Sigtap::Plan::FILE], Dir.children(dir)
    end
  end

  def test_a_class_that_does_not_build_is_in_the_plan_with_its_trouble
    plan = Sigtap::Plan.new(plan_of("unknown"))

    assert plan.class?("Broken")
    assert_match(/\ARBS::NoTypeFoundError: .*Could not find Nope\z/, plan.trouble_of("Broken"))
    assert_nil plan.trouble_of("Plain")
    assert_equal %i[twice], plan.signatures("Plain", "singleton").keys
  end

  def test_signatures_that_do_not_load_are_the_plan_s_trouble
    assert_match(/no-such-library/, Sigtap::Plan.new(plan_of("stubless")).trouble)
  end

  def test_no_plan_is_a_process_sigtap_run_did_not_start
    Dir.mktmpdir do |dir|
      error = assert_raises(RuntimeError) { Sigtap::Plan.read(dir) }
      assert_includes error.message, "`sigtap run`"
    end
  end

  def test_config_from_env_resolves_defaults_sample_and_relative_paths
    shop = File.join(FIXTURES, "shop")
    default = Sigtap::Config.from_env({ "SIGTAP_ROOT" => shop })
    assert_equal shop, default.root
    assert_equal Sigtap::Sampling::DEFAULT, default.sample
    assert_equal File.join(shop, ".sigtap"), default.dir
    assert_equal [], default.skips
    refute default.narrow
    refute default.untyped
    assert default.checked?(File.join(shop, "lib/shop/pricing.rb"))
    assert default.beside_checked?(File.join(shop, "visit.rb"))
    assert_equal "lib/shop/pricing.rb", default.place(File.join(shop, "lib/shop/pricing.rb"))

    custom = Sigtap::Config.from_env({
      "SIGTAP_ROOT" => shop,
      "SIGTAP_SAMPLE" => "all",
      "SIGTAP_DIR" => "tmp/out",
      "SIGTAP_SKIP" => "Shop::Cart, Shop::Pricing#label ",
      "SIGTAP_NARROW" => "1",
      "SIGTAP_UNTYPED" => "1"
    })
    assert_equal "all", custom.sample
    assert_equal File.join(shop, "tmp/out"), custom.dir
    assert_equal %w[Shop::Cart Shop::Pricing#label], custom.skips
    assert custom.narrow
    assert custom.untyped
    refute custom.watch_class?("Shop::Cart", File.join(shop, "lib/shop/cart.rb"))
    assert_nil custom.only

    only = Sigtap::Config.from_env({ "SIGTAP_ROOT" => shop, "SIGTAP_ONLY" => "Shop::Cart, Shop::Pricing.discount" })
    assert only.asked_class?("Shop::Pricing")
    refute only.asked_class?("Shop::Cart::Item")
    assert only.asked?("Shop::Cart", "Shop::Cart#add")
    assert only.asked?("Shop::Pricing", "Shop::Pricing.discount")
    refute only.asked?("Shop::Pricing", "Shop::Pricing.label")
  end
end
