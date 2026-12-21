require "minitest/autorun"
require_relative "../../app/lib/watch_coverage"

# Rails を起動しなくても `ruby test/lib/watch_coverage_test.rb` で動く
class WatchCoverageTest < Minitest::Test
  def test_encode_and_parse_round_trip
    secs = [ 0, 1, 2, 3, 7, 10, 11 ]
    assert_equal "0-3,7,10-11", WatchCoverage.encode(secs)
    assert_equal secs, WatchCoverage.parse("0-3,7,10-11")
  end

  def test_encode_empty
    assert_equal "", WatchCoverage.encode([])
  end

  def test_parse_ignores_bad_parts
    assert_equal [ 1, 2, 5 ], WatchCoverage.parse("1-2,abc,5,9-3,-4, ")
    assert_equal [], WatchCoverage.parse(nil)
    assert_equal [], WatchCoverage.parse(123)
  end

  def test_parse_caps_huge_values
    assert_equal [], WatchCoverage.parse("999999")
    assert_equal WatchCoverage::MAX_SECONDS, WatchCoverage.parse("0-999999").size
  end

  def test_merge_unions_pages
    list = [
      '{"id":5,"watchedRanges":"0-14"}',
      { "watchedRanges" => "10-20,30" },
      '{"id":9}',
      "not json",
      nil
    ]
    assert_equal "0-20,30", WatchCoverage.merge(list)
  end
end
