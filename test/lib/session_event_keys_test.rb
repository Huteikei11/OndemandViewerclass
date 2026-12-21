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
  # --- 再開位置・経過時間 ---
  def ev(type, vt, el, extra = {})
    { "eventType" => type, "videoTime" => vt, "sessionElapsed" => el }.merge(extra)
  end

  def test_resume_point_uses_position_at_leave
    log = [ ev("concentration_5sec", 29.7, 1170.6), ev("session_end", 32.4, 1173.2, "playingAtEnd" => true) ]
    assert_equal [ 32.4, 1173.2 ], SessionEventKeys.resume_point(log)
  end

  def test_resume_point_paused_end_keeps_elapsed_of_last_event
    # 止めたまま放置して離れたとき: 位置は離れた時点、経過時間は放置した時間を含めない
    log = [ ev("video_pause", 20.0, 100.0), ev("session_end", 20.0, 400.0) ]
    assert_equal [ 20.0, 100.0 ], SessionEventKeys.resume_point(log)
  end

  def test_resume_point_without_session_end
    log = [ ev("video_play", 5.0, 10.0), ev("concentration_5sec", 9.0, 14.0) ]
    assert_equal [ 9.0, 14.0 ], SessionEventKeys.resume_point(log)
  end

  def test_resume_point_ignores_zero_position_at_end
    log = [ ev("video_skip", 30.0, 50.0), ev("session_end", 0.0, 50.2) ]
    assert_equal [ 30.0, 50.0 ], SessionEventKeys.resume_point(log)
    assert_equal [ 0.0, 0.0 ], SessionEventKeys.resume_point([])
    assert_equal [ 0.0, 0.0 ], SessionEventKeys.resume_point(nil)
  end

  # --- 記録がある時間の合計 ---
  def at(sec)
    Time.at(1_765_766_400 + sec)
  end

  def test_active_seconds_skips_gap_between_pages
    rows = [
      [ at(0), "session_start" ], [ at(30), "concentration_5sec" ], [ at(60), "session_end" ],
      [ at(6 * 3600), "session_resumed" ], [ at(6 * 3600 + 40), "session_end" ]
    ]
    assert_in_delta 100.0, SessionEventKeys.active_seconds(rows), 0.001
  end

  def test_active_seconds_page_without_end_counts_to_its_last_event
    rows = [
      [ at(0), "session_start" ], [ at(50), "concentration_5sec" ],   # 離れた記録なし
      [ at(3600), "session_resumed" ], [ at(3610), "session_end" ]
    ]
    assert_in_delta 60.0, SessionEventKeys.active_seconds(rows), 0.001
  end

  def test_active_seconds_handles_unordered_and_stray_end
    rows = [
      [ at(20), "session_end" ], [ at(0), "concentration_5sec" ], [ at(25), "session_end" ],
      [ at(100), "session_resumed" ], [ at(110), "video_play" ]
    ]
    # 0〜20 と 100〜110。25 の session_end はどこにも属さないので無視
    assert_in_delta 30.0, SessionEventKeys.active_seconds(rows), 0.001
    assert_nil SessionEventKeys.active_seconds([])
  end
  def test_active_seconds_skips_calibration
    rows = [
      [ t(0), "session_start" ], [ t(0), "calibration_open" ], [ t(60_000), "calibration_close" ],
      [ t(70_000), "video_play" ], [ t(100_000), "session_end" ]
    ]
    assert_in_delta 40.0, SessionEventKeys.active_seconds(rows), 0.001
  end

  def test_active_seconds_redo_calibration_and_unclosed
    rows = [
      [ t(0), "session_start" ], [ t(30_000), "calibration_open" ], [ t(40_000), "calibration_close" ],
      [ t(50_000), "session_end" ],
      [ t(60_000), "session_resumed" ], [ t(65_000), "calibration_open" ], [ t(80_000), "session_end" ]
    ]
    # 1ページ目 50-10=40、2ページ目 20-15=5
    assert_in_delta 45.0, SessionEventKeys.active_seconds(rows), 0.001
  end

  def test_active_seconds_same_ms_open_before_start
    rows = [ [ t(0), "calibration_open" ], [ t(0), "session_start" ], [ t(20_000), "calibration_close" ], [ t(30_000), "session_end" ] ]
    assert_in_delta 10.0, SessionEventKeys.active_seconds(rows), 0.001
  end
end
