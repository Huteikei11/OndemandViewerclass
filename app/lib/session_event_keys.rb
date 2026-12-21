# セッション保存時のイベント重複チェック用。
#
# ブラウザのイベント時刻は Date.now() のミリ秒（整数）で届く。以前は 1000 で整数除算していたため
# 秒未満が切り捨てられ、すでに保存したイベントと同じ秒に起きた別のイベントが「重複」として捨てられていた。
# ここではミリ秒とイベント種別の組で重複を判定する。
#
# 修正前に保存された行は秒単位（usec == 0）なので、それらとは「秒 + イベント種別」で照合し、
# 修正をデプロイした時点で進行中のセッションでも同じイベントが二重に入らないようにする。
module SessionEventKeys
  module_function

  # ブラウザから届いた timestamp（ミリ秒）を整数にする。数値でなければ nil
  def ms_from_client(value)
    case value
    when Integer then value
    when Float then value.round
    when String then Integer(value, 10) rescue (Float(value).round rescue nil)
    end
  end

  def time_from_ms(ms)
    Time.at(Rational(ms, 1000))
  end

  # 既存の [timestamp, event_type] の組から照合用の集合を作る
  def build_index(rows)
    exact = {}
    legacy = {}
    rows.each do |time, event_type|
      next if time.nil?
      exact[[ (time.to_r * 1000).round, event_type ]] = true
      legacy[[ time.to_i, event_type ]] = true if time.usec.zero?
    end
    { exact: exact, legacy: legacy }
  end

  def duplicate?(index, ms, event_type)
    index[:exact].key?([ ms, event_type ]) || index[:legacy].key?([ ms.div(1000), event_type ])
  end

  # 同じリクエスト内で同じイベントが二度出てきても一度だけ入れるよう、採用したものを索引に足す
  def remember(index, ms, event_type)
    index[:exact][[ ms, event_type ]] = true
  end

  # session_id なしで届いた記録のうち、すでにこのユーザー・この動画のどれかのセッションに入っているイベントがあれば、
  # そのセッションを返す（いちばん古いセッション）。なければ nil。
  # 「session_end」はページ離脱のたびに付くので照合に使わず、先頭から数件だけ見る。
  def session_holding_events(user, video, timestamp_log, sample: 5)
    keys = holding_keys(timestamp_log, sample: sample)
    return nil if keys.empty?

    scope = TimestampEvent.joins(:learning_session)
                          .where(learning_sessions: { user_id: user.id, video_id: video.id })
    keys.each do |ms, event_type|
      hit = scope.where(event_type: event_type, timestamp: time_from_ms(ms))
                 .order(:learning_session_id).first
      return hit.learning_session if hit
    end
    nil
  end

  # 照合に使う [ミリ秒, イベント種別] を先頭から sample 件（session_end と不正な行は除く）
  def holding_keys(timestamp_log, sample: 5)
    Array(timestamp_log).filter_map do |event|
      next unless event.is_a?(Hash)
      type = event["eventType"].to_s
      next if type.empty? || type == "session_end"
      ms = ms_from_client(event["timestamp"])
      [ ms, type ] if ms
    end.first(sample)
  end
end
