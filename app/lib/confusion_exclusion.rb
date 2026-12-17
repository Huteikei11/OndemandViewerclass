require "json"

# 「？」ボタンを押した前後を、集中度（5秒ごとのスコア）の計算から外すための区間を求める。
#
# 理由: ボタンを押すと、手元やボタンを見るために視線が画面の下へ動き、顔の特徴点も乱れる
#   （Linson ら 2022, AIED: 「わからない」ボタンと Webカメラを併用した試作で報告された注意点）。
#   その間の低いスコアは「集中していない」ではなく「ボタンを操作していた」ことを表すので、集中度からは外す。
#
# 外す範囲（論文に秒数の指定はないので、操作の流れと記録の仕組みから決めた値。変えるときは
#   player.html.erb の CONFUSION_EXCLUDE_* も同じ値にそろえる）
#   - 押す BEFORE_SEC 秒前から: ボタンを探して視線と手を動かし始める時間
#   - 押した AFTER_SEC 秒後まで: 「記録しました」の表示とコメント欄が出て、動画に視線を戻すまで
#   - コメントを書いたときは、最後に入力した AFTER_COMMENT_SEC 秒後まで延ばす
#     （書いている間は視線がずっと入力欄にある。ただし押してから MAX_COMMENT_SEC 秒で打ち切る）
# 5秒ごとのスコアは、記録した時刻の直前 SCORE_WINDOW_SEC 秒の平均なので、その5秒が外す範囲に
#   少しでも重なれば、その点を丸ごと外す。結果として、1回押すと5秒スコアがおおむね2点外れる。
#
# 記録そのもの（DBの値）は変えない。分析画面・CSVで外して見せるだけ。
#
# Rails を起動しなくても `ruby -Itest test/lib/confusion_exclusion_test.rb` でテストできるように、
# ActiveRecord には依存しない（event_type, session_elapsed, additional_data を持つものなら何でもよい）。
module ConfusionExclusion
  BEFORE_SEC = 2.0
  AFTER_SEC = 3.0
  AFTER_COMMENT_SEC = 2.0
  MAX_COMMENT_SEC = 60.0
  SCORE_WINDOW_SEC = 5.0

  # 集中度の「5秒ごとのスコア」を表すイベント
  SCORE_EVENT_TYPE = "concentration_5sec".freeze
  # 区間を求めるのに使うイベント
  EVENT_TYPES = %w[confusion_mark confusion_comment confusion_close].freeze

  module_function

  def settings
    {
      before_sec: BEFORE_SEC,
      after_sec: AFTER_SEC,
      after_comment_sec: AFTER_COMMENT_SEC,
      max_comment_sec: MAX_COMMENT_SEC,
      score_window_sec: SCORE_WINDOW_SEC
    }
  end

  # 1セッション分のイベントから、外す区間 [[開始, 終了], ...]（セッション経過秒）を返す。重なる区間はまとめる。
  def intervals(events)
    marks = []
    ends_by_mark = Hash.new { |h, k| h[k] = [] }

    events.each do |e|
      type = value(e, :event_type).to_s
      next unless EVENT_TYPES.include?(type)
      elapsed = value(e, :session_elapsed)
      next if elapsed.nil?
      elapsed = elapsed.to_f
      data = parse(value(e, :additional_data))
      mark_id = data["markId"]

      case type
      when "confusion_mark"
        marks << { at: elapsed, mark_id: mark_id }
      when "confusion_close"
        # activeSec: 押してから最後にコメント欄を操作した（入力・送信・閉じる）までの秒
        active = data["activeSec"]
        ends_by_mark[mark_id] << { active_sec: active&.to_f, at: elapsed } if mark_id
      when "confusion_comment"
        ends_by_mark[mark_id] << { active_sec: nil, at: elapsed } if mark_id
      end
    end

    raw = marks.map do |m|
      start = m[:at] - BEFORE_SEC
      finish = m[:at] + AFTER_SEC
      ends_by_mark[m[:mark_id]].each do |c|
        last_activity = c[:active_sec] ? m[:at] + c[:active_sec] : c[:at]
        last_activity = [ last_activity, m[:at] + MAX_COMMENT_SEC ].min
        finish = [ finish, last_activity + AFTER_COMMENT_SEC ].max if last_activity >= m[:at]
      end
      [ start, finish ]
    end

    merge(raw)
  end

  # 記録時刻 elapsed のスコア（直前 window 秒の平均）が、外す区間に重なるか
  def excluded?(elapsed, intervals, window: SCORE_WINDOW_SEC)
    return false if elapsed.nil? || intervals.empty?
    t = elapsed.to_f
    from = t - window
    intervals.any? { |s, f| from < f && t > s }
  end

  # 5秒ごとのスコアのイベントで、外すべきものか
  def excluded_score_event?(event, intervals)
    value(event, :event_type).to_s == SCORE_EVENT_TYPE && excluded?(value(event, :session_elapsed), intervals)
  end

  # 1セッションのイベントをまとめて調べ、5秒スコアの合計・外した数・平均（外す前と後）を返す
  def score_summary(events)
    list = events.to_a
    ivs = intervals(list)
    scores = list.select { |e| value(e, :event_type).to_s == SCORE_EVENT_TYPE && !value(e, :concentration_score).nil? }
    kept = scores.reject { |e| excluded?(value(e, :session_elapsed), ivs) }
    {
      intervals: ivs,
      total: scores.size,
      excluded: scores.size - kept.size,
      sum_all: scores.sum { |e| value(e, :concentration_score).to_f },
      sum_kept: kept.sum { |e| value(e, :concentration_score).to_f },
      kept: kept.size
    }
  end

  def merge(raw)
    raw.sort_by(&:first).each_with_object([]) do |(s, f), acc|
      if acc.any? && s <= acc.last[1]
        acc.last[1] = [ acc.last[1], f ].max
      else
        acc << [ s, f ]
      end
    end
  end

  def value(e, key)
    if e.is_a?(Hash)
      e.key?(key) ? e[key] : e[key.to_s]
    else
      e.public_send(key)
    end
  end

  def parse(d)
    return d if d.is_a?(Hash)
    return {} if d.nil? || d.to_s.empty?
    parsed = JSON.parse(d.to_s)
    parsed.is_a?(Hash) ? parsed : {}
  rescue JSON::ParserError
    {}
  end
end
