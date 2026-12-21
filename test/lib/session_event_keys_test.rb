require "minitest/autorun"
require_relative "../../app/lib/session_event_keys"

# Rails を起動しなくても `ruby test/lib/session_event_keys_test.rb` で動く
class SessionEventKeysTest < Minitest::Test
  def t(ms)
    SessionEventKeys.time_from_ms(ms)
  end

  def test_keeps_milliseconds
    assert_equal 1765766400123, (t(1765766400123).to_r * 1000).round
  end

  def test_same_second_different_event_is_not_duplicate
    index = SessionEventKeys.build_index([ [ t(1765766400123), "score_change" ] ])
    refute SessionEventKeys.duplicate?(index, 1765766400999, "score_change")
    refute SessionEventKeys.duplicate?(index, 1765766400123, "answer_submit")
  end

  def test_same_event_is_duplicate
    index = SessionEventKeys.build_index([ [ t(1765766400123), "score_change" ] ])
    assert SessionEventKeys.duplicate?(index, 1765766400123, "score_change")
  end

  def test_rows_saved_before_fix_match_by_second_and_type
    legacy_row = Time.at(1765766400) # 以前の保存方法（秒に切り捨て）
    index = SessionEventKeys.build_index([ [ legacy_row, "score_change" ] ])
    assert SessionEventKeys.duplicate?(index, 1765766400456, "score_change")
    refute SessionEventKeys.duplicate?(index, 1765766400456, "answer_submit")
    refute SessionEventKeys.duplicate?(index, 1765766401456, "score_change")
  end

  def test_remember_blocks_repeat_within_one_request
    index = SessionEventKeys.build_index([])
    refute SessionEventKeys.duplicate?(index, 1765766400123, "video_play")
    SessionEventKeys.remember(index, 1765766400123, "video_play")
    assert SessionEventKeys.duplicate?(index, 1765766400123, "video_play")
  end

  def test_ms_from_client
    assert_equal 1765766400123, SessionEventKeys.ms_from_client(1765766400123)
    assert_equal 1765766400124, SessionEventKeys.ms_from_client(1765766400123.6)
    assert_equal 1765766400123, SessionEventKeys.ms_from_client("1765766400123")
    assert_nil SessionEventKeys.ms_from_client(nil)
    assert_nil SessionEventKeys.ms_from_client("abc")
  end

  def test_holding_keys_skip_session_end_and_bad_rows
    log = [
      { "timestamp" => 1765766400100, "eventType" => "session_end" },
      { "timestamp" => "x", "eventType" => "video_play" },
      "not a hash",
      { "timestamp" => 1765766400200, "eventType" => "session_resumed" },
      { "timestamp" => 1765766400300.4, "eventType" => "test_init" }
    ]
    assert_equal [ [ 1765766400200, "session_resumed" ], [ 1765766400300, "test_init" ] ], SessionEventKeys.holding_keys(log)
    assert_equal [], SessionEventKeys.holding_keys(nil)
    assert_equal 1, SessionEventKeys.holding_keys(log, sample: 1).size
  end
end
