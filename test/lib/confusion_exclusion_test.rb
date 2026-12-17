require "minitest/autorun"
require "json"
require_relative "../../app/lib/confusion_exclusion"

# Rails を起動しなくても `ruby -Itest test/lib/confusion_exclusion_test.rb` で動く
class ConfusionExclusionTest < Minitest::Test
  def ev(type, elapsed, data: {}, score: nil)
    { event_type: type, session_elapsed: elapsed, additional_data: data.to_json, concentration_score: score }
  end

  def mark(elapsed, id)
    ev("confusion_mark", elapsed, data: { markId: id })
  end

  def test_no_marks_no_intervals
    assert_equal [], ConfusionExclusion.intervals([ ev("concentration_5sec", 5, score: 80) ])
  end

  def test_press_without_comment_excludes_2s_before_to_3s_after
    ivs = ConfusionExclusion.intervals([ mark(100, "a") ])
    assert_equal [ [ 98.0, 103.0 ] ], ivs
  end

  def test_comment_typing_extends_until_2s_after_last_activity
    ivs = ConfusionExclusion.intervals([
      mark(100, "a"),
      ev("confusion_comment", 112, data: { markId: "a", comment: "ここ" }),
      ev("confusion_close", 112, data: { markId: "a", activeSec: 12, sent: true })
    ])
    assert_equal [ [ 98.0, 114.0 ] ], ivs
  end

  def test_idle_open_comment_box_does_not_extend
    # コメント欄を開いたまま放置して、90秒後に閉じた。最後に触ったのは押した1秒後
    ivs = ConfusionExclusion.intervals([
      mark(100, "a"),
      ev("confusion_close", 190, data: { markId: "a", activeSec: 1, sent: false })
    ])
    assert_equal [ [ 98.0, 103.0 ] ], ivs
  end

  def test_old_data_without_close_uses_comment_time_with_cap
    ivs = ConfusionExclusion.intervals([
      mark(100, "a"),
      ev("confusion_comment", 300, data: { markId: "a", comment: "あとで送った" })
    ])
    assert_equal [ [ 98.0, 100.0 + 60 + 2 ] ], ivs
  end

  def test_comment_for_other_mark_is_ignored
    ivs = ConfusionExclusion.intervals([
      mark(100, "a"),
      ev("confusion_comment", 130, data: { markId: "zzz", comment: "x" })
    ])
    assert_equal [ [ 98.0, 103.0 ] ], ivs
  end

  def test_overlapping_presses_are_merged
    ivs = ConfusionExclusion.intervals([ mark(100, "a"), mark(104, "b"), mark(200, "c") ])
    assert_equal [ [ 98.0, 107.0 ], [ 198.0, 203.0 ] ], ivs
  end

  def test_score_whose_5s_window_overlaps_is_excluded
    ivs = [ [ 98.0, 103.0 ] ]
    refute ConfusionExclusion.excluded?(93, ivs)   # 88〜93: 重ならない
    refute ConfusionExclusion.excluded?(98, ivs)   # 93〜98: 境目で接するだけ
    assert ConfusionExclusion.excluded?(99, ivs)
    assert ConfusionExclusion.excluded?(103, ivs)
    assert ConfusionExclusion.excluded?(107.9, ivs) # 102.9〜107.9: 少し重なる
    refute ConfusionExclusion.excluded?(108, ivs)  # 103〜108: 接するだけ
  end

  def test_score_summary_counts_and_averages
    events = [
      ev("concentration_5sec", 95, score: 80),
      mark(100, "a"),
      ev("concentration_5sec", 100, score: 20),
      ev("concentration_5sec", 105, score: 30),
      ev("concentration_5sec", 110, score: 90),
      ev("video_pause", 101, score: 70) # 5秒スコア以外は数えない
    ]
    s = ConfusionExclusion.score_summary(events)
    assert_equal 4, s[:total]
    assert_equal 2, s[:excluded]
    assert_equal 2, s[:kept]
    assert_in_delta 220.0, s[:sum_all]
    assert_in_delta 170.0, s[:sum_kept]
  end

  def test_only_5sec_scores_are_excluded
    ivs = [ [ 98.0, 103.0 ] ]
    assert ConfusionExclusion.excluded_score_event?(ev("concentration_5sec", 100, score: 10), ivs)
    refute ConfusionExclusion.excluded_score_event?(ev("video_pause", 100, score: 10), ivs)
  end

  def test_works_with_objects_and_broken_json
    obj = Struct.new(:event_type, :session_elapsed, :additional_data, :concentration_score)
    ivs = ConfusionExclusion.intervals([ obj.new("confusion_mark", 50, "not json", nil), obj.new("confusion_mark", nil, "{}", nil) ])
    assert_equal [ [ 48.0, 53.0 ] ], ivs
  end
end
