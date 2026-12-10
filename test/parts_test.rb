# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "sigtap"

class PartsTest < Minitest::Test
  def test_a_shape_names_classes_and_never_values
    assert_equal "nil", Sigtap::Shape.of(nil)
    assert_equal "bool", Sigtap::Shape.of(false)
    assert_equal "Array[String | Integer]", Sigtap::Shape.of(["a", 1, "b", :never_seen])
    assert_equal "Hash[Symbol, Array[Integer]]", Sigtap::Shape.of({ a: [1] })
    assert_equal "Array[Array[Array]]", Sigtap::Shape.of([[[[1]]]])
    assert_equal "BasicObject", Sigtap::Shape.of(BasicObject.new)
    assert_equal "(anonymous class)", Sigtap::Shape.of(Class.new.new)
  end

  def test_an_empty_collection_names_no_element
    assert_equal "Array", Sigtap::Shape.of([])
    assert_equal "Hash", Sigtap::Shape.of({})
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

  def test_shapes_0_never_lets_go
    sampling = Sigtap::Sampling.parse("shapes:0")

    assert(Array.new(50) { sampling.see(:method, :a) }.none?(&:release))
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
end
