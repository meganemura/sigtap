# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "json"
require "tmpdir"
require "fileutils"
require "sigtap"
require "sigtap/plan"

# Runs the real command on small projects under test/fixtures, in a process of its own.
class RunTest < Minitest::Test
  EXE = File.expand_path("../exe/sigtap", __dir__)
  LIB = File.expand_path("../lib", __dir__)

  FIXTURES = File.expand_path("fixtures", __dir__)

  def test_a_required_keyword_supplies_the_positional_hash_even_with_optional_keys
    Dir.mktmpdir do |root|
      %w[lib sig].each { Dir.mkdir(File.join(root, _1)) }
      File.write(File.join(root, "sig/store.rbs"), <<~RBS)
        interface _RowUpdater
          def update: (id: Integer, ?note: String) -> bool
        end
        interface _OptionalUpdater
          def update: (?id: Integer, ?note: String) -> bool
        end
        class Store
          def writer: () -> _RowUpdater
          def optional: () -> _OptionalUpdater
          def strict: () -> _RowUpdater
        end
      RBS
      File.write(File.join(root, "lib/store.rb"), <<~RUBY)
        class Row
          def update(attributes) = true
        end
        class Strict
          def update(attributes, **nil) = true
        end
        class Store
          def writer = Row.new
          def optional = Row.new
          def strict = Strict.new
        end
      RUBY
      script = "require 'store'; s = Store.new; s.writer.update(id: 1); s.writer.update(id: 1, note: 'a'); s.optional; s.strict"
      out, err, status = Open3.capture3(RbConfig.ruby, "-I#{LIB}", EXE, "run", "--", RbConfig.ruby, "-Ilib", "-e", script, chdir: root)
      assert_predicate status, :success?, err
      assert_includes out, "Store#optional"
      assert_includes out, "Store#strict"
      refute_includes out, "Store#writer"
      assert_includes out, "2 findings: 3 methods of 1 class watched in 1 process, 4 calls"
    end
  end

  def sigtap(fixture, *args, env: {})
    out, err, status = Open3.capture3(env, RbConfig.ruby, "-I#{LIB}", EXE, *args, chdir: File.expand_path("fixtures/#{fixture}", __dir__))
    [out, err, status.exitstatus]
  end

  # A signature read under a hypothesis holds only while the def it was
  # read from answers: a later define_method refutes each hypothesis it
  # carries.
  def test_a_replaced_def_refutes_the_static_hypothesis
    Dir.mktmpdir do |root|
      %w[lib sig].each { Dir.mkdir(File.join(root, _1)) }
      File.write(File.join(root, "sig/box.rbs"), <<~RBS)
        class Box
          %a{hypothesis: H_static} %a{hypothesis: H_closed} def size: () -> Integer
          %a{hypothesis: H_static} def name: () -> String
        end
      RBS
      File.write(File.join(root, "lib/box.rb"), "class Box\n  def size = 3\n  def name = \"box\"\nend\n")
      script = "require 'box'; Box.new.size; Box.send(:define_method, :size) { 4 }; Box.new.size; Box.new.name"
      out, err, status = Open3.capture3(RbConfig.ruby, "-I#{LIB}", EXE, "run", "--", RbConfig.ruby, "-Ilib", "-e", script, chdir: root)
      assert_predicate status, :success?, err
      assert_includes out, "refuted: H_static: Box#size is answered by -e:1, not the def its signature was read from"
      assert_includes out, "refuted: H_closed: Box#size is answered by -e:1, not the def its signature was read from"
      refute_includes out, "Box#name is answered"
    end
  end

# A type of an instance variable holds while nothing outside the project
# writes it. `--ivars` names each library frame that did, under the
# hypothesis it refutes, and leaves out what the project wrote itself,
# in a block the library ran or in a writer the library called.
def test_ivars_names_the_library_frames_that_write_a_typed_variable
  Dir.mktmpdir do |root|
    Dir.mktmpdir do |gems|
      %w[lib sig].each { Dir.mkdir(File.join(root, _1)) }
      File.write(File.join(root, "sig/box.rbs"), <<~RBS)
        class Box
          @size: Integer
          @name: String
          @count: Integer
          @free: untyped
          def size: () -> Integer
        end
      RBS
      File.write(File.join(root, "lib/box.rb"), <<~RUBY)
        class Box
          attr_writer :name
          def initialize = (@size = 1; @name = "a"; @count = 0; @free = nil)
          def size = @size
          def grow = @size += 1
        end
      RUBY
      File.write(File.join(gems, "kit.rb"), <<~RUBY)
        module Kit
          def self.poke(box) = box.instance_variable_set(:@size, "two")
          def self.free(box) = box.instance_variable_set(:@free, 2)
          def self.each(box) = yield(box)
          def self.rename(box) = box.public_send(:name=, "b")
        end
        module ActionController
          module Testing
            def clear_instance_variables_between_requests = remove_instance_variable(:@count)
          end
        end
        class Box
          module GeneratedAttributeMethods
            def count! = @count = 5
          end
          include GeneratedAttributeMethods
          include ActionController::Testing
        end
      RUBY
      script = "require 'box'; require #{File.join(gems, "kit.rb").inspect}; b = Box.new; Kit.each(b) { _1.grow }; " \
               "Kit.rename(b); Kit.free(b); b.count!; b.clear_instance_variables_between_requests; Kit.poke(b)"
      out, err, status = Open3.capture3(RbConfig.ruby, "-I#{LIB}", EXE, "run", "--ivars", "--", RbConfig.ruby, "-Ilib", "-e", script, chdir: root)
      assert_predicate status, :success?, err
      lines = out.lines.map(&:chomp).grep(/\A(refuted|modeled):/)
      assert_equal [
        "refuted: H_lib_ivar_frame: Box @size written by #{File.join(gems, "kit.rb")}:2 (Kernel#instance_variable_set) (once)",
        "refuted: H_rails_generated: Box @count written by #{File.join(gems, "kit.rb")}:14 (Box::GeneratedAttributeMethods#count!) (once)",
        "modeled: reset between requests: Box @count written by #{File.join(gems, "kit.rb")}:9 (ActionController::Testing#clear_instance_variables_between_requests) (once)"
      ].sort, lines.sort
      plain, = Open3.capture3(RbConfig.ruby, "-I#{LIB}", EXE, "run", "--", RbConfig.ruby, "-Ilib", "-e", script, chdir: root)
      assert_empty plain.lines.grep(/\A(refuted|modeled):/)
    end
  end
end

  def test_a_signature_manifest_supplies_libraries_without_a_steepfile
    Dir.mktmpdir do |root|
      %w[lib sig].each { Dir.mkdir(File.join(root, _1)) }
      File.write(File.join(root, "sig/manifest.yaml"), "dependencies:\n  - name: date\n  - name: ipaddr\n")
      File.write(File.join(root, "sig/visit.rbs"), <<~RBS)
        class Visit < Date
          def self.days: (Array[IPAddr]) -> Array[Date]
        end
      RBS
      File.write(File.join(root, "lib/visit.rb"), "class Visit < Date\n  def self.days(ips) = [1]\nend\n")
      out, err, status = Open3.capture3(RbConfig.ruby, "-I#{LIB}", EXE, "run", "--", RbConfig.ruby,
                                       "-Ilib", "-e", "require 'date'; require 'ipaddr'; require 'visit'; Visit.days([])", chdir: root)
      assert_predicate status, :success?, err
      assert_includes out, "Visit.days: return expected ::Array[::Date], given Array[Integer]"
      refute_includes out, "not watched:"
    end
  end

  def test_a_return_finding_describes_the_sample_without_printing_values
    source = <<~RUBY
      require_relative "lib/changes"
      list = Array.new(500, "ok")
      list[494] = :private_tag
      list[495] = 123456
      raise unless Changes.check_labels(list).equal?(list)
    RUBY
    out, err, status = sigtap("changes", "run", "--fail", "--", RbConfig.ruby, "-e", source)
    assert_equal 1, status, out + err
    assert_includes out, "Changes.check_labels: return expected ::Array[::String], given Array[String | Integer]"
    refute_includes out + err, "123456"
    refute_includes out + err, "private_tag"
  end

  def test_mutating_a_collection_does_not_change_its_argument_type
    source = <<~RUBY
      require_relative "lib/changes"
      list = [7]
      batch = Batch.new([1])
      raise unless Changes.echo(batch).equal?(batch)
      tagged = []
      def tagged.tag = :ok
      raise unless Changes.tagged(tagged) == :ok
      counts = { books: "two" }
      raise unless Changes.labels(list).equal?(list) && list == ["7"]
      raise unless Changes.counts(items: counts).equal?(counts) && counts == { books: 3 }
    RUBY
    out, err, status = sigtap("changes", "run", "--fail", "--", RbConfig.ruby, "-e", source)
    assert_equal 0, status, out + err
    assert_includes out, "0 findings:"
  end

  def test_nested_collections_are_checked_before_their_contents_change
    source = <<~RUBY
      require_relative "lib/changes"
      row = [7]
      groups = [row, row].freeze
      raise unless Changes.nested(groups).equal?(groups) && row == ["7"]
      raise unless groups.first.equal?(groups.last)
      counts = { books: "two" }
      data = { row: { counts: counts }.freeze }
      raise unless Changes.nested_counts(data).equal?(data) && counts == { books: 3 }
    RUBY
    out, err, status = sigtap("changes", "run", "--fail", "--", RbConfig.ruby, "-e", source)
    assert_equal 0, status, out + err
    assert_includes out, "0 findings:"
  end

  def test_an_invalid_nested_collection_still_breaks_the_argument_type
    source = <<~RUBY
      require_relative "lib/changes"
      Changes.nested([[7]])
      Changes.nested([["wrong"]])
    RUBY
    out, err, status = sigtap("changes", "run", "--fail", "--", RbConfig.ruby, "-e", source)
    assert_equal 1, status, out + err
    assert_includes out, "Changes.nested: argument groups expected ::Array[::Array[::Integer]], given Array[Array[String]] (1 call)"
  end

  def test_sampling_distinguishes_callers_even_when_the_final_shapes_match
    source = <<~RUBY
      require_relative "lib/changes"
      Changes.labels([7])
      Changes.labels([9])
      Changes.labels(["wrong"])
      Changes.bad_return([8])
    RUBY
    out, err, status = sigtap("changes", "run", "--fail", "--", RbConfig.ruby, "-e", source)
    assert_equal 1, status, out + err
    assert_includes out, "Changes.labels: argument items expected ::Array[::Integer], given Array[String] (1 call)"
    assert_includes out, "Changes.bad_return: return expected ::Array[::String], given Array[bool] (1 call)"
    assert_includes out, "2 findings:"
    assert_includes out, "4 calls in 3 shapes"
  end

  def test_a_run_goes_to_its_end_and_lists_each_break_once
    out, err, status = sigtap("shop", "run", "--", RbConfig.ruby, "visit.rb")

    assert_equal <<~TEXT, out
      visited
      Shop::Cart#add: argument price expected ::Integer, given Float (1 call)
        at lib/shop/cart.rb:9, called from visit.rb:10
      Shop::Cart#total: return expected ::Integer, given Float (1 call)
        at lib/shop/cart.rb:14, called from visit.rb:11
      Shop::Pricing.discount: argument code expected ::String, given nil (3 calls)
        at lib/shop/pricing.rb:5, called from visit.rb:14
      Shop::Pricing.label: return expected ::String, given nil (1 call)
        at lib/shop/pricing.rb:9, called from visit.rb:16
      4 findings: 7 methods of 2 classes watched in 1 process, 13 calls in 9 shapes
    TEXT
    assert_equal "", err
    assert_equal 0, status
  end

  def test_nil_returns_are_allowed_only_by_the_annotated_signatures
    Dir.mktmpdir do |root|
      %w[lib sig].each { Dir.mkdir(File.join(root, _1)) }
      File.write(File.join(root, "sig/lookup.rbs"), <<~RBS)
        class Lookup
          %a{implicitly-returns-nil}
          def find: () -> String
          def self.fetch: %a{implicitly-returns-nil} () -> String
          def required: () -> String
        end
      RBS
      File.write(File.join(root, "lib/lookup.rb"), <<~RUBY)
        class Lookup
          def find = nil
          def self.fetch = nil
          def required = nil
        end
      RUBY
      out, err, status = Open3.capture3(RbConfig.ruby, "-I#{LIB}", EXE, "run", "--", RbConfig.ruby,
                                       "-Ilib", "-e", "require 'lookup'; Lookup.new.find; Lookup.fetch; Lookup.new.required", chdir: root)
      assert_predicate status, :success?, err
      assert_empty err
      assert_includes out, "Lookup#required: return expected ::String, given nil"
      assert_includes out, "1 finding: 3 methods"
    end
  end

  def test_a_project_preloaded_with_r_is_watched_through_its_at_exit
    [["ruby", "-r./exit_visit"], [RbConfig.ruby, "-r", "./exit_visit"]].each do |command|
      out, err, status = sigtap("shop", "run", "--fail", "--", *command, "-e", "puts ARGV.inspect", "--", "-rapp")

      assert_equal "", err
      assert_equal 1, status
      assert_includes out, '["-rapp"]'
      assert_includes out, "Shop::Pricing.label: return expected ::String, given nil (1 call)"
      assert_includes out, "1 finding: 2 methods of 1 class watched in 1 process, 1 call"
    end
  end

  def test_a_non_ruby_command_keeps_its_arguments_and_its_ruby_child_is_watched
    out, err, status = sigtap("shop", "run", "--", "sh", "-c", 'echo "$1"; exec "$2" visit.rb', "wrapper", "-rapp", RbConfig.ruby)

    assert_equal "", err
    assert_equal 0, status
    assert_includes out, "-rapp\nvisited\n"
    assert_includes out, "4 findings: 7 methods of 2 classes watched in 1 process, 13 calls"
  end

  def test_a_child_preload_before_rubyopt_makes_the_report_incomplete
    Dir.mktmpdir do |dir|
      out, err, status = sigtap("shop", "run", "--fail", "--dir", dir, "--", "sh", "-c",
                                'exec "$1" -r./exit_visit -e "puts :hello"', "wrapper", RbConfig.ruby)

      assert_equal "", err
      assert_equal 1, status
      assert_includes out, "hello\nnot watched: 1 process: lib/shop/pricing.rb loaded before sigtap"
      assert_includes out, "0 findings: 0 methods of 0 classes watched in 0 processes, 0 calls"
      methods, _, code = sigtap("shop", "report", dir, "--methods")
      assert_equal 1, code
      assert_includes methods, "lib/shop/pricing.rb loaded before sigtap"
      json, = sigtap("shop", "report", dir, "--json")
      assert_includes JSON.parse(json.lines.first).fetch("trouble").fetch("message"), "loaded before sigtap"
    end
  end

  def test_a_preloaded_helper_can_defer_a_require_or_a_call_until_after_the_report
    Dir.mktmpdir do |dir|
      helper = File.join(dir, "late.rb")
      File.write(helper, 'at_exit { require "./lib/shop/pricing"; Shop::Pricing.label(0); puts :finished }')
      ['puts :started', 'require "./lib/shop/pricing"; puts :started'].each do |program|
        out, err, status = sigtap("shop", "run", "--fail", "--", "sh", "-c",
                                  'exec "$1" -r"$2" -e "$3"', "wrapper", RbConfig.ruby, helper, program)

        assert_equal "", err
        assert_equal 1, status
        assert_includes out, "started\nfinished\n"
        assert_includes out, "not watched: 1 process: lib/shop/pricing.rb ran after sigtap finished"
      end
    end
  end

  def test_a_later_class_body_does_not_hide_a_child_preload
    out, err, status = sigtap("shop", "run", "--fail", "--", "sh", "-c",
                              'exec "$1" -r./exit_visit -e "$2"', "wrapper", RbConfig.ruby,
                              'require_relative "lib/shop/cart"; Shop::Cart.new.total')

    assert_equal "", err
    assert_equal 1, status
    assert_includes out, "lib/shop/pricing.rb loaded before sigtap"
    assert_includes out, "watched in 1 process, 2 calls"
  end

  def test_a_checked_file_the_gemspec_loads_does_not_count_as_a_child_preload
    Dir.mktmpdir do |root|
      Dir.mkdir(File.join(root, "lib"))
      File.write(File.join(root, "Gemfile"), "gemspec\n")
      File.write(File.join(root, "lib/metadata.rb"), "module Example; VERSION = '1.0.0'; end\n")
      File.write(File.join(root, "example.gemspec"), <<~RUBY)
        require_relative "lib/metadata"
        Gem::Specification.new do |s|
          s.name = "example"
          s.version = Example::VERSION
          s.authors = ["Example"]
          s.summary = "Example"
        end
      RUBY
      env = {
        "BUNDLE_GEMFILE" => File.join(root, "Gemfile"), "BUNDLE_LOCKFILE" => File.join(root, "Gemfile.lock"),
        "BUNDLE_FROZEN" => "false", "BUNDLE_DEPLOYMENT" => "false",
        "SIGTAP_CHECKED" => "lib", "SIGTAP_ROOT" => root, "SIGTAP_DIR" => root,
        "RUBYOPT" => "-rbundler/setup -r#{LIB}/sigtap/setup"
      }
      out, err, status = Open3.capture3(env, RbConfig.ruby, "-e", "puts Example::VERSION", chdir: root)
      assert_predicate status, :success?, err
      assert_includes out, "1.0.0"
      assert_empty Dir[File.join(root, "*.jsonl")]
    end
  end

  def test_loading_a_library_outside_the_checked_folders_is_not_a_missed_preload
    out, err, status = sigtap("shop", "run", "--fail", "--", "sh", "-c",
                              'exec "$1" -rset -e "puts :hello"', "wrapper", RbConfig.ruby)

    assert_equal "", err
    assert_equal 0, status
    assert_includes out, "hello"
    refute_includes out, "not watched:"
  end

  def test_all_checks_every_call
    out, = sigtap("shop", "run", "--sample", "all", "--", RbConfig.ruby, "visit.rb")

    assert_includes out, "Shop::Pricing.discount: argument code expected ::String, given nil (3 calls)"
    assert_includes out, "13 calls, each checked"
  end

  def test_a_method_is_let_go_after_quiet_calls_and_still_works
    out, _, status = sigtap("shop", "run", "--sample", "shapes:2", "--", RbConfig.ruby, "visit.rb", env: { "VISITS" => "6" })

    assert_includes out, "visited"
    # `add` and `discount` are let go after two calls that repeat a shape.
    # What sampling costs: the cake's Float price comes after that and is not seen.
    refute_includes out, "Shop::Cart#add"
    assert_includes out, "11 calls in 7 shapes, 2 methods let go (later calls of them were not seen)"
    assert_equal 0, status
  end

  def test_methods_names_each_method_and_why_one_is_not_watched
    out, = sigtap("shop", "run", "--sample", "shapes:2", "--methods", "--", RbConfig.ruby, "visit.rb", env: { "VISITS" => "6" })

    assert_equal <<~TEXT, out
      visited
      watched, then let go (3 calls): Shop::Cart#add
      watched (1 call): Shop::Cart#empty?
      watched (1 call): Shop::Cart#initialize
      watched (1 call): Shop::Cart#names
      watched (1 call): Shop::Cart#total
      watched, then let go (3 calls): Shop::Pricing.discount
      watched (1 call): Shop::Pricing.label
    TEXT

    out, = sigtap("edges", "run", "--methods", "--", RbConfig.ruby, "lib/edges.rb")

    assert_includes out, "watched (2 calls): Edges::Tag#shout\n"
    assert_includes out, <<~TEXT
      not watched: Edges#first_of: has a parameter with no name
      not watched: Edges.first_of: has a parameter with no name
      not watched: Edges::Box#content: runs in C
      not watched: Edges::Box#note=: runs in C
      not watched: Edges::Ghost: was not loaded
      not watched: Edges::Tag#name: runs in C
      not watched: Edges::Tag.new: runs in C
      not watched: Symbol: has no class body in the checked code
    TEXT
  end

  def test_fail_turns_a_finding_into_exit_1
    _, _, status = sigtap("shop", "run", "--fail", "--", RbConfig.ruby, "visit.rb")

    assert_equal 1, status
  end

  def test_the_command_s_own_failure_wins
    out, _, status = sigtap("shop", "run", "--fail", "--", RbConfig.ruby, "-e", "exit 7")

    assert_equal 7, status
    assert_equal "0 findings: 0 methods of 0 classes watched in 0 processes, 0 calls\n", out
  end

  def test_a_skipped_method_and_a_skipped_class_are_left_alone
    out, = sigtap("shop", "run", "--skip", "Shop::Pricing.discount,Shop::Cart", "--", RbConfig.ruby, "visit.rb")

    refute_includes out, "Shop::Pricing.discount"
    refute_includes out, "Shop::Cart"
    assert_includes out, "Shop::Pricing.label"
  end

  def test_only_the_named_methods_and_classes_are_watched
    out, = sigtap("shop", "run", "--only", "Shop::Pricing.discount,Shop::Cart", "--methods", "--", RbConfig.ruby, "visit.rb")
    watched = out.lines.grep(/\Awatched /).map { _1.split.last }

    assert_includes watched, "Shop::Pricing.discount"
    assert(watched.any? { _1.start_with?("Shop::Cart#") })
    refute_includes watched, "Shop::Pricing.label"
    assert_includes out, "not watched: Shop::Pricing.label: is not named by --only"
  end

  def test_json_lines
    out, = sigtap("shop", "run", "--json", "--", RbConfig.ruby, "visit.rb")
    entries = out.lines.drop(1).map { JSON.parse(_1) }

    assert_equal(
      { "finding" => { "method" => "Shop::Cart#add", "kind" => "argument", "name" => "price", "expected" => "::Integer", "given" => ["Float"],
                       "count" => 1, "left" => 0, "at" => "lib/shop/cart.rb:9", "from" => ["visit.rb:10"], "entered" => [] } },
      entries.first
    )
    assert_equal(
      { "summary" => { "findings" => 4, "refused" => 0, "processes" => 1, "classes" => 2, "methods" => 7, "not_watched" => 0, "calls" => 13, "shapes" => 9, "checks" => 11, "released" => 0 } },
      entries.last
    )
  end

  def test_processes_are_added_up_and_report_reads_the_folder_again
    Dir.mktmpdir do |dir|
      out, = sigtap("shop", "run", "--dir", dir, "--", RbConfig.ruby, "two_visits.rb")
      # The child starts with the parent's rows and must not write them again.
      assert_includes out, "Shop::Pricing.discount: argument code expected ::String, given nil (1 call)"
      assert_includes out, "Shop::Pricing.label: return expected ::String, given nil (1 call)"
      assert_includes out, "in 2 processes"

      again, _, status = sigtap("shop", "report", dir)
      assert_equal out, again
      assert_equal 1, status
    end
  end

  def test_a_module_with_a_name_method_of_its_own_is_watched
    out, = sigtap("named", "run", "--", RbConfig.ruby, "lib/label.rb")

    assert_equal <<~TEXT, out
      price
      4
      Plain.twice: argument text expected ::String, given Integer (1 call)
        at lib/label.rb:9, called from lib/label.rb:13
      Plain.twice: return expected ::String, given Integer (1 call)
        at lib/label.rb:9, called from lib/label.rb:13
      2 findings: 2 methods of 2 classes watched in 1 process, 2 calls, each checked
    TEXT
  end

  # The fixture reads its caller, throws, raises, rescues, retries, yields,
  # and calls methods that share a body. Its output is the same watched and not.
  def test_watching_changes_nothing_the_code_can_see_and_reports_only_real_breaks
    plain, = Open3.capture2(RbConfig.ruby, "lib/edges.rb", chdir: File.expand_path("fixtures/edges", __dir__))
    out, = sigtap("edges", "run", "--sample", "all", "--", RbConfig.ruby, "lib/edges.rb")

    assert_match(/\AObject#main\nthrown\nrefused\n/, plain)
    assert_equal <<~TEXT, out.delete_prefix(plain)
      Edges.greet: argument loud expected bool, given nil (1 call)
        at lib/edges.rb:16, called from lib/edges.rb:67
      Edges.greet: argument name expected ::String, given Symbol (1 call)
        at lib/edges.rb:16, called from lib/edges.rb:68
      Edges.number: return expected ::Integer, given nil (1 call)
        at lib/edges.rb:20, called from lib/edges.rb:70
      Edges::Box#large: argument count expected ::Integer, given Symbol (1 call)
        at lib/edges.rb:54, called from lib/edges.rb:77
      Edges::Tag#shout: argument mark expected ::String, given Integer (1 call)
        at lib/edges.rb:39, called from lib/edges.rb:74
      not watched: 4 methods run in C (attr_reader and its like, members of a Data or a Struct)
      not watched: 2 methods have a parameter with no name
      not watched: 1 class with signatures was not loaded
      not watched: 1 class has no class body in the checked code (a class of a library or of Ruby that the signatures describe)
      5 findings: 21 methods of 3 classes watched in 1 process, 18 calls, each checked
    TEXT
  end

  # A check leaves a value as it found it: it takes none of the program's
  # random numbers, runs no enumerator, and asks a BasicObject nothing.
  def test_a_check_leaves_the_values_it_looks_at_as_they_were
    plain, = Open3.capture2(RbConfig.ruby, "use.rb", chdir: File.expand_path("fixtures/seen", __dir__))
    out, _, status = sigtap("seen", "run", "--sample", "all", "--", RbConfig.ruby, "use.rb")

    assert_equal "rand 37\nlines 3\nghost returned\nkept\nlate not loaded\ncounts 0\n", plain
    assert_equal <<~TEXT, out.delete_prefix(plain)
      Seen.keep: argument note expected ::String?, given BasicObject (1 call)
        at lib/seen.rb:19, called from use.rb:23
      Seen.keep: argument tag expected ::String?, given BasicObject (1 call)
        at lib/seen.rb:19, called from use.rb:23
      Seen.keep: argument thing expected ::String, given BasicObject (1 call)
        at lib/seen.rb:19, called from use.rb:23
      Seen.keep: return expected ::String, given BasicObject (1 call)
        at lib/seen.rb:19, called from use.rb:23
      Seen.pick: argument list expected ::Array[::Integer], given Array[Integer | String] (1 call)
        at lib/seen.rb:11, called from use.rb:13
      Seen.words: return expected ::Enumerator[::String, untyped], given Array[String] (1 call)
        at lib/seen.rb:15, called from use.rb:18
      6 findings: 7 methods of 1 class watched in 1 process, 8 calls, each checked
    TEXT
    assert_equal 0, status
  end

  # `ship.rb` stands beside the checked code, as a test does.
  def test_a_finding_names_the_parameter_and_the_lines_that_led_to_the_call
    out, = sigtap("chain", "run", "--", RbConfig.ruby, "ship.rb")

    assert_equal <<~TEXT, out
      book
      Chain.label: argument err expected ::IO, given StringIO (1 call)
        at lib/chain.rb:10, called from ship.rb:9
      Chain.send_out: argument parcel expected ::String, given Array[Integer] (2 calls)
        at lib/chain.rb:6, called from ship.rb:7, ship.rb:8
      Chain.weigh: argument parcel expected ::String, given Array[Integer] (2 calls)
        at lib/chain.rb:8, called from lib/chain.rb:6, entered from ship.rb:7, ship.rb:8
      3 findings: 3 methods of 1 class watched in 1 process, 5 calls, each checked
    TEXT
  end

  def test_signatures_that_do_not_load_stop_the_watching_and_not_the_code
    out, _, status = sigtap("stubless", "run", "--", RbConfig.ruby, "lib/plain.rb")

    assert_match(/\A4\nnot watched: signatures: .*no-such-library/, out)
    assert_equal 0, status
  end

  # The command line refuses a wrong sample, so the process gets one from the environment here.
  def test_startup_can_report_a_binary_exception_before_json_loads
    Dir.mktmpdir do |dir|
      out, err, status = Open3.capture3({ "SIGTAP_DIR" => dir, "RUBYOPT" => nil }, RbConfig.ruby,
                                       "--disable-gems", "-I#{LIB}", "-rsigtap/setup", "-e",
                                       'Sigtap::Setup.blind(RuntimeError.new("bad \xff".b)); puts defined?(JSON).inspect', chdir: dir)
      assert_predicate status, :success?, err
      assert_equal "nil\n", out
      assert_equal "RuntimeError: bad �", JSON.parse(File.read(Dir[File.join(dir, "*-blind.jsonl")].fetch(0))).fetch("blind")
    end
  end

  def test_a_process_that_could_not_start_watching_is_in_the_report
    out, err, status = sigtap("shop", "run", "--fail", "--", RbConfig.ruby, "visit.rb", env: { "SIGTAP_SAMPLE" => "half" })

    assert_equal <<~TEXT, out
      visited
      not watched: 1 process: ArgumentError: SIGTAP_SAMPLE is `all`, `shapes`, or `shapes:N`, not `half`
      0 findings: 0 methods of 0 classes watched in 0 processes, 0 calls
    TEXT
    assert_includes err, "sigtap: not watching: ArgumentError"
    assert_equal 1, status
  end

  # Before, the exception was written down as a check that broke, and the loop ran on to its deadline.
  def test_an_exception_another_thread_sends_during_a_check_reaches_the_code
    out, _, status = sigtap("late", "run", "--sample", "all", "--", RbConfig.ruby, "stop.rb")

    assert_match(/\Astopped\n0 findings: 2 methods of 1 class watched in 1 process, \d+ calls, each checked\n\z/, out)
    assert_equal 0, status
  end

  def test_a_term_goes_on_to_the_command_and_the_report_says_what_it_saw
    Open3.popen3(RbConfig.ruby, "-I#{LIB}", EXE, "run", "--", RbConfig.ruby, "wait.rb", chdir: File.expand_path("fixtures/late", __dir__)) do |_, out, _, run|
      assert_equal "ready\n", out.gets
      Process.kill("TERM", run.pid)

      assert_equal "0 findings: 2 methods of 1 class watched in 1 process, 1 call, each checked\n", out.read
      assert_equal 128 + Signal.list.fetch("TERM"), run.value.exitstatus
    end
  end

  def test_narrow_lists_the_types_a_signature_allows_and_no_call_used
    out, _, status = sigtap("depot", "run", "--narrow", "--", RbConfig.ruby, "lib/depot.rb")

    # `size` takes a String and an Array, as its signature says, so it has no line.
    # `parse` returns a nil of its own after it rescues, so it has none either.
    # `fetch` ends one call with a raise, which is no nil it returned.
    assert_equal <<~TEXT, out
      narrow: Depot.find: argument id is ::Integer | ::String, no call gave ::String (4 calls) at lib/depot.rb:5
      narrow: Depot.find: argument note is ::String?, no call gave ::String (4 calls) at lib/depot.rb:5
      narrow: Depot.find: return is ::String?, no call returned nil (4 calls) at lib/depot.rb:5
      narrow: Depot.fetch: return is ::String?, no call returned nil (1 call, 1 more did not return) at lib/depot.rb:19
      0 findings: 5 methods of 1 class watched in 1 process, 14 calls in 11 shapes
    TEXT
    assert_equal 0, status
  end

  def test_untyped_lists_the_shapes_the_calls_gave_where_a_signature_says_untyped
    out, _, status = sigtap("depot", "run", "--untyped", "--fail", "--", RbConfig.ruby, "lib/depot.rb")

    # `count` is an Integer in the signature, so it has no line.
    # The call that raised gave a note and returned nothing.
    assert_equal <<~TEXT, out
      untyped: Depot.store: argument note, calls gave String, nil (4 calls) at lib/depot.rb:25
      untyped: Depot.store: return, calls returned Integer, String (3 calls) at lib/depot.rb:25
      0 findings: 5 methods of 1 class watched in 1 process, 14 calls in 11 shapes
    TEXT
    assert_equal 0, status
  end

  def test_untyped_places_of_two_processes_are_added_up_and_report_reads_them_again
    Dir.mktmpdir do |dir|
      out, = sigtap("depot", "run", "--untyped", "--json", "--dir", dir, "--", RbConfig.ruby, "lib/depot.rb", env: { "FORK" => "1" })

      assert_equal(
        [{ "untyped" => { "method" => "Depot.store", "where" => "argument note", "given" => ["Array[Integer]", "String", "nil"], "calls" => 5,
                          "at" => "lib/depot.rb:25",
                          "seen" => { "Array[Integer]" => [1, "lib/depot.rb:53"], "String" => [2, "lib/depot.rb:45"], "nil" => [2, "lib/depot.rb:46"] } } },
         { "untyped" => { "method" => "Depot.store", "where" => "return", "given" => %w[Integer String], "calls" => 4, "at" => "lib/depot.rb:25",
                          "seen" => { "Integer" => [2, "lib/depot.rb:46"], "String" => [2, "lib/depot.rb:45"] } } }],
        out.lines.map { JSON.parse(_1) }.select { _1.key?("untyped") }
      )

      again, _, status = sigtap("depot", "report", dir)
      assert_includes again, "untyped: Depot.store: argument note, calls gave Array[Integer], String, nil (5 calls) at lib/depot.rb:25\n"
      assert_equal 0, status
    end
  end

  # `store` is let go after its third call, and keeps what the three gave.
  def test_a_method_with_an_untyped_place_is_let_go_like_any_other
    out, = sigtap("depot", "run", "--untyped", "--sample", "shapes:1", "--", RbConfig.ruby, "lib/depot.rb")

    assert_includes out, "untyped: Depot.store: argument note, calls gave String, nil (3 calls before it was let go)"
    assert_includes out, "untyped: Depot.store: return, calls returned Integer, String (3 calls before it was let go)"
    assert_includes out, "let go"
  end

  def test_a_type_one_process_used_is_used
    out, = sigtap("depot", "run", "--narrow", "--", RbConfig.ruby, "lib/depot.rb", env: { "FORK" => "1" })

    refute_includes out, "argument id"
    assert_includes out, "narrow: Depot.find: return is ::String?, no call returned nil (5 calls)"
  end

  # Holding on to `find` until a call used every type would hold on to it for good.
  def test_a_method_with_a_type_no_call_used_is_let_go_and_its_line_says_so
    out, = sigtap("depot", "run", "--narrow", "--sample", "shapes:2", "--", RbConfig.ruby, "lib/depot.rb", env: { "VISITS" => "9" })

    assert_includes out, "narrow: Depot.find: return is ::String?, no call returned nil (3 calls before it was let go)"
    assert_includes out, "1 method let go (later calls of it were not seen)"
  end

  # A Symbol counts by its name, so the order that is not in the signature is
  # found after one that is. A number counts by its class, and the call that
  # repeats a broken shape with a count the signature takes is not counted.
  # `only` raised for the order its signature rules out, so that is no finding.
  def test_a_signature_that_lists_values_is_checked_by_value
    out, _, status = sigtap("pick", "run", "--", RbConfig.ruby, "lib/pick.rb")

    assert_equal <<~TEXT, out
      Pick.go: argument order expected :rule | :rotate, given Symbol (1 call)
        at lib/pick.rb:7, called from lib/pick.rb:19
      Pick.take: argument count expected 1 | 2, given Integer (2 calls)
        at lib/pick.rb:9, called from lib/pick.rb:21, lib/pick.rb:23
      refused: Pick.only: argument order expected :rule, given Symbol (1 call, none returned)
        at lib/pick.rb:11, called from lib/pick.rb:26
      2 findings: 3 methods of 1 class watched in 1 process, 8 calls in 5 shapes
    TEXT
    assert_equal 0, status
  end

  # Each kind of type a signature can name, kept once and broken once.
  # `Kinds::Box#swap` takes a type parameter, which any value fits.
  def test_each_kind_of_type_is_checked_as_its_signature_says
    out, _, status = sigtap("kinds", "run", "--sample", "all", "--", RbConfig.ruby, "use.rb")

    assert_equal <<~TEXT, out
      used
      Kinds.apply: argument block expected ^(::Integer) -> ::String, given Method (1 call)
        at lib/kinds.rb:19, called from use.rb:21
      Kinds.call_name: argument _thing expected ::Kinds::_Named, given Integer (1 call)
        at lib/kinds.rb:13, called from use.rb:15
      Kinds.flip: argument point expected ::Kinds::point, given Hash[Symbol, Integer] (1 call)
        at lib/kinds.rb:15, called from use.rb:17
      Kinds.lookup: return expected ::Kinds::id, given Float (1 call)
        at lib/kinds.rb:11, called from use.rb:13
      Kinds.rack: return expected ::Kinds::Shelf, given Kinds::Box (1 call)
        at lib/kinds.rb:21, called from use.rb:23
      Kinds.repeat: argument count expected ::int, given String (1 call)
        at lib/kinds.rb:9, called from use.rb:11
      Kinds.show: argument _value expected ::_ToS, given BasicObject (1 call)
        at lib/kinds.rb:5, called from use.rb:7
      Kinds.sum: argument list expected ::_Each[::Integer], given Integer (1 call)
        at lib/kinds.rb:7, called from use.rb:9
      Kinds.weight: argument size expected ::Kinds::size, given Symbol (1 call)
        at lib/kinds.rb:17, called from use.rb:19
      Kinds::Box#times: argument count expected ::Integer, given String (1 call)
        at lib/kinds.rb:34, called from use.rb:28
      Kinds::Crate#count: return expected ::Integer, given String (1 call)
        at lib/kinds.rb:46, called from use.rb:32
      Kinds::Crate#initialize: argument count expected ::Integer, given String (1 call)
        at lib/kinds.rb:41, called from lib/kinds.rb:39, entered from use.rb:32
      Kinds::Crate.new: argument count expected ::Integer, given String (1 call)
        at lib/kinds.rb:39, called from use.rb:32
      Kinds::Shelf#kind: return expected class, given String (1 call)
        at lib/kinds.rb:54, called from use.rb:44
      Kinds::Shelf#me: return expected self, given Integer (1 call)
        at lib/kinds.rb:52, called from use.rb:42
      Kinds::Shelf.build: argument _from expected instance, given BasicObject (1 call)
        at lib/kinds.rb:50, called from use.rb:40
      refused: Kinds::Crate.new: arguments expected [out T] (T item, ?::Integer count) -> ::Kinds::Crate[T] (1 call, none returned)
        at lib/kinds.rb:39, called from use.rb:34
      16 findings: 18 methods of 4 classes watched in 1 process, 36 calls, each checked
    TEXT
    assert_equal 0, status
  end

  def test_a_class_whose_signature_names_no_type_is_not_watched_and_the_rest_is
    out, _, status = sigtap("unknown", "run", "--", RbConfig.ruby, "lib/plain.rb")
    sig = File.expand_path("fixtures/unknown/sig/unknown.rbs", __dir__)

    assert_equal <<~TEXT, out
      4
      Plain.twice: argument text expected ::String, given Integer (1 call)
        at lib/plain.rb:9, called from lib/plain.rb:13
      Plain.twice: return expected ::String, given Integer (1 call)
        at lib/plain.rb:9, called from lib/plain.rb:13
      not watched: Broken: RBS::NoTypeFoundError: #{sig}:3:12...3:16: Could not find Nope
      2 findings: 1 method of 1 class watched in 1 process, 1 call, each checked
    TEXT
    assert_equal 0, status
  end

  def test_a_run_preserves_existing_reports_and_plans_before_starting_the_command
    Dir.mktmpdir do |root|
      %w[events.jsonl plan.json].each do |file|
        dir = File.join(root, file.split(".").first)
        Dir.mkdir(dir)
        path = File.join(dir, file)
        File.write(path, "existing")
        out, err, status = sigtap("shop", "run", "--dir", dir, "--", RbConfig.ruby, "-e", "puts :started")
        assert_equal 2, status
        assert_empty out
        assert_includes err, "--dir"
        assert_equal "existing", File.read(path)
      end
    end
  end

  def test_a_directory_name_is_not_a_glob
    Dir.mktmpdir do |root|
      other = File.join(root, "run1")
      dir = File.join(root, "run[1]")
      Dir.mkdir(other)
      path = File.join(other, "events.jsonl")
      File.write(path, "existing")
      out, err, status = sigtap("shop", "run", "--dir", dir, "--", RbConfig.ruby, "visit.rb")
      assert_equal 0, status, err
      assert_includes out, "Shop::"
      assert_equal "existing", File.read(path)
      report, = sigtap("shop", "report", dir)
      assert_equal out.delete_prefix("visited\n"), report
    end
  end

  # The plan the run writes is for its own processes, and it leaves the folder as it found it.
  def test_a_run_leaves_no_plan_behind_and_a_process_it_did_not_start_is_not_watched
    Dir.mktmpdir do |dir|
      sigtap("shop", "run", "--dir", dir, "--", RbConfig.ruby, "visit.rb")
      refute_path_exists File.join(dir, Sigtap::Plan::FILE)

      setup = File.expand_path("../lib/sigtap/setup.rb", __dir__)
      _, err, = Open3.capture3({ "SIGTAP_DIR" => dir }, RbConfig.ruby, "-r#{setup}", "visit.rb", chdir: File.expand_path("fixtures/shop", __dir__))
      assert_includes err, "only a process that `sigtap run` started is watched"
      out, = sigtap("shop", "report", dir)
      assert_includes out, "only a process that `sigtap run` started is watched"
    end
  end

  def test_without_narrow_or_untyped_there_is_no_such_line
    out, = sigtap("depot", "run", "--", RbConfig.ruby, "lib/depot.rb")

    refute_includes out, "narrow:"
    refute_includes out, "untyped:"
  end

  def test_a_wrong_sample_is_refused_before_the_command_runs
    out, err, status = sigtap("shop", "run", "--sample", "half", "--", RbConfig.ruby, "visit.rb")

    assert_equal "", out
    assert_includes err, "`all`, `shapes`, or `shapes:N`"
    assert_equal 2, status
  end
  def test_a_steepfile_may_check_one_file
    Dir.mktmpdir do |root|
      FileUtils.cp_r(Dir[File.join(FIXTURES, "shop", "*")], root)
      File.write(File.join(root, "Steepfile"), "target :lib do\n  signature \"sig\"\n  check \"lib/shop/cart.rb\"\nend\n")
      out, err, status = Open3.capture3(RbConfig.ruby, "-I#{LIB}", EXE, "run", "--methods", "--", RbConfig.ruby, "visit.rb", chdir: root)

      assert_equal 0, status.exitstatus, err
      assert_includes out, "(1 call): Shop::Cart#total\n"
      refute_match(/^watched.*Shop::Pricing/, out)
    end
  end

  def test_diff_says_which_findings_are_new_and_which_are_gone
    Dir.mktmpdir do |dir|
      row = ->(method, expected) { JSON.generate("finding" => { "method" => method, "kind" => "return", "name" => nil, "expected" => expected, "given" => ["Integer"] }) }
      File.write(File.join(dir, "base.jsonl"), [row.("A#x", "String"), row.("A#y", "String")].join("\n") + "\n")
      File.write(File.join(dir, "new.jsonl"), [row.("A#y", "String"), row.("A#z", "Symbol")].join("\n") + "\n")
      out, err, status = Open3.capture3(RbConfig.ruby, "-I#{LIB}", EXE, "diff", "base.jsonl", "new.jsonl", chdir: dir)

      assert_equal <<~TEXT, out, err
        new: A#z: return expected Symbol, given Integer
        gone: A#x: return expected String, given Integer
        1 new, 1 gone
      TEXT
      assert_equal 1, status.exitstatus
    end
  end
end
