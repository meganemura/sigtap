# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "json"
require "tmpdir"
require "sigtap"

# Runs the real command on small projects under test/fixtures, in a process of its own.
class RunTest < Minitest::Test
  EXE = File.expand_path("../exe/sigtap", __dir__)
  LIB = File.expand_path("../lib", __dir__)

  def sigtap(fixture, *args, env: {})
    out, err, status = Open3.capture3(env, RbConfig.ruby, "-I#{LIB}", EXE, *args, chdir: File.expand_path("fixtures/#{fixture}", __dir__))
    [out, err, status.exitstatus]
  end

  def test_a_run_goes_to_its_end_and_lists_each_break_once
    out, err, status = sigtap("shop", "run", "--", RbConfig.ruby, "visit.rb")

    assert_equal <<~TEXT, out
      visited
      Shop::Cart#add: argument expected ::Integer, given Float (1 check)
      Shop::Cart#total: return expected ::Integer, given Float (1 check)
      Shop::Pricing.discount: argument expected ::String, given nil (1 check)
      Shop::Pricing.label: return expected ::String, given nil (1 check)
      4 findings: 7 methods of 3 classes watched in 1 process, 9 of 13 calls checked, 0 methods released
    TEXT
    assert_equal "", err
    assert_equal 0, status
  end

  def test_all_checks_every_call
    out, = sigtap("shop", "run", "--sample", "all", "--", RbConfig.ruby, "visit.rb")

    assert_includes out, "Shop::Pricing.discount: argument expected ::String, given nil (3 checks)"
    assert_includes out, "13 of 13 calls checked"
  end

  def test_a_method_is_let_go_after_quiet_calls_and_still_works
    out, _, status = sigtap("shop", "run", "--sample", "shapes:2", "--", RbConfig.ruby, "visit.rb", env: { "VISITS" => "6" })

    assert_includes out, "visited"
    # `add` and `discount` are let go after two calls that repeat a shape.
    # What sampling costs: the cake's Float price comes after that and is not seen.
    refute_includes out, "Shop::Cart#add"
    assert_includes out, "7 of 11 calls checked, 2 methods released"
    assert_equal 0, status
  end

  def test_fail_turns_a_finding_into_exit_1
    _, _, status = sigtap("shop", "run", "--fail", "--", RbConfig.ruby, "visit.rb")

    assert_equal 1, status
  end

  def test_the_command_s_own_failure_wins
    out, _, status = sigtap("shop", "run", "--fail", "--", RbConfig.ruby, "-e", "exit 7")

    assert_equal 7, status
    assert_equal "0 findings: 0 methods of 0 classes watched in 0 processes, 0 of 0 calls checked, 0 methods released\n", out
  end

  def test_a_skipped_method_and_a_skipped_class_are_left_alone
    out, = sigtap("shop", "run", "--skip", "Shop::Pricing.discount,Shop::Cart", "--", RbConfig.ruby, "visit.rb")

    refute_includes out, "Shop::Pricing.discount"
    refute_includes out, "Shop::Cart"
    assert_includes out, "Shop::Pricing.label"
  end

  def test_json_lines
    out, = sigtap("shop", "run", "--json", "--", RbConfig.ruby, "visit.rb")
    entries = out.lines.drop(1).map { JSON.parse(_1) }

    assert_equal(
      { "finding" => { "method" => "Shop::Cart#add", "kind" => "argument", "expected" => "::Integer", "given" => ["Float"], "count" => 1 } },
      entries.first
    )
    assert_equal(
      { "summary" => { "findings" => 4, "processes" => 1, "classes" => 3, "methods" => 7, "calls" => 13, "checks" => 9 } },
      entries.last
    )
  end

  def test_processes_are_added_up_and_report_reads_the_folder_again
    Dir.mktmpdir do |dir|
      out, = sigtap("shop", "run", "--dir", dir, "--", RbConfig.ruby, "two_visits.rb")
      # The child starts with the parent's rows and must not write them again.
      assert_includes out, "Shop::Pricing.discount: argument expected ::String, given nil (1 check)"
      assert_includes out, "Shop::Pricing.label: return expected ::String, given nil (1 check)"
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
      Plain.twice: argument expected ::String, given Integer (1 check)
      Plain.twice: return expected ::String, given Integer (1 check)
      2 findings: 2 methods of 2 classes watched in 1 process, 2 of 2 calls checked, 0 methods released
    TEXT
  end

  # The fixture reads its caller, throws, raises, yields, and calls methods
  # that share a body. Its output is the same watched and not.
  def test_watching_changes_nothing_the_code_can_see_and_reports_only_real_breaks
    plain, = Open3.capture2(RbConfig.ruby, "lib/edges.rb", chdir: File.expand_path("fixtures/edges", __dir__))
    out, = sigtap("edges", "run", "--sample", "all", "--", RbConfig.ruby, "lib/edges.rb")

    # Ruby 3.3 names the caller `main`, later ones `Object#main`.
    assert_match(/\A(Object#)?main\nthrown\nrefused\n/, plain)
    assert_equal <<~TEXT, out.delete_prefix(plain)
      Edges.greet: argument expected ::String, given Symbol (1 check)
      Edges.greet: argument expected bool, given nil (1 check)
      Edges::Box#large: argument expected ::Integer, given Symbol (1 check)
      3 findings: 16 methods of 2 classes watched in 1 process, 13 of 13 calls checked, 0 methods released
    TEXT
  end

  def test_signatures_that_do_not_load_stop_the_watching_and_not_the_code
    out, _, status = sigtap("stubless", "run", "--", RbConfig.ruby, "lib/plain.rb")

    assert_match(/\A4\nnot watched: signatures: .*no-such-library/, out)
    assert_equal 0, status
  end

  def test_narrow_lists_the_types_a_signature_allows_and_no_call_used
    out, _, status = sigtap("depot", "run", "--narrow", "--", RbConfig.ruby, "lib/depot.rb")

    # `size` takes a String and an Array, as its signature says, so it has no line.
    assert_equal <<~TEXT, out
      narrow: Depot.find: argument id is ::Integer | ::String, never ::String (4 calls)
      narrow: Depot.find: argument note is ::String?, never ::String (4 calls)
      narrow: Depot.find: return is ::String?, never nil (4 calls)
      0 findings: 2 methods of 1 classes watched in 1 process, 3 of 6 calls checked, 0 methods released
    TEXT
    assert_equal 0, status
  end

  def test_a_type_one_process_used_is_used
    out, = sigtap("depot", "run", "--narrow", "--", RbConfig.ruby, "lib/depot.rb", env: { "FORK" => "1" })

    refute_includes out, "argument id"
    assert_includes out, "narrow: Depot.find: return is ::String?, never nil (5 calls)"
  end

  def test_a_method_with_a_type_no_call_used_is_not_let_go
    out, = sigtap("depot", "run", "--narrow", "--sample", "shapes:2", "--", RbConfig.ruby, "lib/depot.rb", env: { "VISITS" => "9" })

    assert_includes out, "narrow: Depot.find: return is ::String?, never nil (10 calls)"
    assert_includes out, "0 methods released"
  end

  def test_without_narrow_there_is_no_such_line
    out, = sigtap("depot", "run", "--", RbConfig.ruby, "lib/depot.rb")

    refute_includes out, "narrow:"
  end

  def test_a_wrong_sample_is_refused_before_the_command_runs
    out, err, status = sigtap("shop", "run", "--sample", "half", "--", RbConfig.ruby, "visit.rb")

    assert_equal "", out
    assert_includes err, "`all` or `shapes:N`"
    assert_equal 2, status
  end
end
