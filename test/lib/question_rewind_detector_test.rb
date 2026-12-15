require "minitest/autorun"
require "json"
require_relative "../../app/lib/question_rewind_detector"

# Rails を起動しなくても `ruby test/lib/question_rewind_detector_test.rb` で動く
class QuestionRewindDetectorTest < Minitest::Test
  QUESTIONS = [ { id: 1, time_position: 60 }, { id: 2, time_position: 180 } ].freeze

  def ev(type, elapsed, video_time: nil, data: {}, id: nil)
    @seq = (@seq || 0) + 1
    { id: id || @seq, event_type: type, session_elapsed: elapsed, video_time: video_time, additional_data: data.to_json }
  end

  def skip_ev(elapsed, from, to)
    ev("video_skip", elapsed, video_time: to, data: { from: from, to: to, direction: to < from ? "後退" : "前進" })
  end

  def test_rewind_while_question_shown_is_counted
    rows = QuestionRewindDetector.detect([
      ev("question_display", 61, video_time: 60.5),
      skip_ev(70, 60.5, 30),
      ev("answer_submit", 100, video_time: 45)
    ], QUESTIONS)

    assert_equal 1, rows.size
    r = rows.first
    assert_equal 1, r[:question_id]
    assert r[:answered]
    assert_equal 1, r[:during_count]
    assert_in_delta 30.5, r[:during_total_sec]
    assert_in_delta 30.0, r[:during_earliest_to]
    assert_in_delta 9.0, r[:first_rewind_delay]
  end

  def test_forward_skip_is_not_a_rewind
    rows = QuestionRewindDetector.detect([
      ev("question_display", 61, video_time: 60.5),
      skip_ev(70, 60.5, 120),
      ev("answer_submit", 100)
    ], QUESTIONS)
    assert_equal 0, rows.first[:during_count]
  end

  def test_rewind_outside_question_is_ignored_and_after_answer_is_separate
    rows = QuestionRewindDetector.detect([
      skip_ev(10, 40, 5),                       # 問題の前: 数えない
      ev("question_display", 61, video_time: 60.5),
      ev("answer_submit", 80),
      skip_ev(95, 70, 50),                      # 回答後15秒: 見直し
      skip_ev(200, 120, 90)                     # 回答後120秒: 数えない
    ], QUESTIONS)
    r = rows.first
    assert_equal 0, r[:during_count]
    assert_equal 1, r[:after_count]
  end

  def test_button_mode_ready_and_display_are_one_window
    rows = QuestionRewindDetector.detect([
      ev("question_ready", 181, video_time: 180.4, data: { questionId: 2 }),
      skip_ev(183, 180.4, 170),                 # 問題文を見る前
      ev("question_reveal", 185, data: { questionId: 2 }),
      ev("question_display", 185, video_time: 170),
      skip_ev(190, 170, 150),
      ev("answer_submit", 200)
    ], QUESTIONS)
    assert_equal 1, rows.size
    r = rows.first
    assert_equal 2, r[:question_id]
    assert_equal 1, r[:before_reveal_count]
    assert_equal 1, r[:during_count]
    assert_in_delta 5.0, r[:first_rewind_delay]
  end

  def test_unanswered_question_is_closed_by_next_question
    rows = QuestionRewindDetector.detect([
      ev("question_display", 61, video_time: 60.2),
      skip_ev(65, 60.2, 20),
      ev("question_display", 300, video_time: 180.1)
    ], QUESTIONS)
    assert_equal [ 1, 2 ], rows.map { |r| r[:question_id] }
    assert_equal [ false, false ], rows.map { |r| r[:answered] }
    assert_equal 1, rows.first[:during_count]
  end

  def test_order_follows_session_elapsed_not_input_order
    rows = QuestionRewindDetector.detect([
      ev("answer_submit", 100),
      skip_ev(70, 60.5, 30),
      ev("question_display", 61, video_time: 60.5)
    ], QUESTIONS)
    assert_equal 1, rows.first[:during_count]
  end

  def test_unknown_question_position_gives_nil_id
    rows = QuestionRewindDetector.detect([ ev("question_display", 10, video_time: 400) ], QUESTIONS)
    assert_nil rows.first[:question_id]
  end

  def test_double_encoded_additional_data
    data = { from: 60, to: 10 }.to_json.to_json
    rows = QuestionRewindDetector.detect([
      ev("question_display", 61, video_time: 60),
      { id: 99, event_type: "video_skip", session_elapsed: 65, video_time: 10, additional_data: data }
    ], QUESTIONS)
    assert_equal 1, rows.first[:during_count]
  end
end
