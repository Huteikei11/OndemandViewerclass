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

  SEGMENT_START_EVENTS = %w[session_start session_resumed].freeze

  # 記録がある時間の合計（秒）。rows は [時刻, イベント種別] の配列。
  # 開いていたページごとに「開いた（session_start / session_resumed）〜離れた（session_end）」を足す。
  # 離れた記録がないページは、次のページを開く直前の最後のイベントまで。どこにも属さない session_end（重複など）は無視する。
  def active_seconds(rows)
    rows = rows.reject { |t, _| t.nil? }.sort_by(&:first)
    return nil if rows.empty?

    total = 0.0
    open_from = nil
    last_t = nil
    rows.each do |t, type|
      if SEGMENT_START_EVENTS.include?(type)
        total += last_t - open_from if open_from
        open_from = t
      elsif type == "session_end"
        if open_from
          total += t - open_from
          open_from = nil
        end
      else
        open_from ||= t
      end
      last_t = t
    end
    total += last_t - open_from if open_from
    total.to_f
  end

  # 次に再開する位置と累積経過時間を、届いた記録から決める。[動画の位置, 経過時間] を返す。
  # - 位置: 最後の記録がページ離脱（session_end）なら、その時点の動画の位置を使う（離れた瞬間の位置なので正確）。
  #   以前は session_end を除いた最後のイベントの位置を使っていたため、読み込み直すと最大5秒ほど前に戻っていた。
  # - 経過時間: 再生中に離れた session_end（playingAtEnd）なら、その時点まで数える。
  #   止まっていたあとの session_end は、離れるまで放置していた時間を含むので、従来どおり直前のイベント時点にする。
  def resume_point(timestamp_log)
    return [ 0.0, 0.0 ] if timestamp_log.nil? || timestamp_log.empty?

    last = timestamp_log.last
    before_end = timestamp_log.reject { |e| e["eventType"] == "session_end" }.last || last
    ended_here = last["eventType"] == "session_end"

    position_from = ended_here && last["videoTime"].to_f > 0 ? last : before_end
    elapsed_from  = ended_here && last["playingAtEnd"] ? last : before_end
    [ position_from["videoTime"].to_f, elapsed_from["sessionElapsed"].to_f ]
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
