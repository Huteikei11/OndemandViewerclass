require "json"

# 問題表示時の巻き戻し検出（2026WINFで受けた指摘への対応）。
#
# 「問題が出たあと、答えを探して動画を巻き戻す人がいるのでは」を、既存のイベントログだけで判定する。
# DBには書き込まない（読み取りのみ）。
#
# 判定のしかた（1セッションずつ、session_elapsed の順に見る）
# - 問題の表示開始: question_ready（「問題を表示」ボタン方式）または question_display。
#   ボタン方式では question_ready → question_display と続くが、同じ問題なら1つの表示として扱う。
# - 問題の表示終了: answer_submit（回答送信）。送信せずに次の問題が出たら「未回答」で閉じる。
# - 巻き戻し: video_skip / video_seek のうち to < from のもの。
#   プレーヤーは2秒以下のシークを記録しないので、2秒を超えて戻したものだけが数えられる。
# - 区分
#   during: 問題文が見えてから回答送信まで（答えを探す巻き戻しの候補。主に見る指標）
#   before_reveal: ボタン方式で、問題が出て「問題を表示」を押す前（問題文はまだ見えていない。参考）
#   after : 回答送信から AFTER_ANSWER_WINDOW 秒以内（回答後の見直し。参考）
# - どの問題か: イベントの questionId を優先し、無ければ表示時の再生位置にいちばん近い問題
#   （QUESTION_MATCH_TOLERANCE 秒以内）を当てる。
#
# Rails を起動しなくても `ruby test/lib/question_rewind_detector_test.rb` でテストできるよう、
# 入力は event_type などを持つ Hash（またはそのメソッドを持つオブジェクト）にしている。
module QuestionRewindDetector
  module_function

  AFTER_ANSWER_WINDOW = 30.0      # 回答後の見直しとして数える秒数（セッション経過時間）
  QUESTION_MATCH_TOLERANCE = 5.0  # 再生位置から問題を当てるときの許容差（秒）

  OPEN_TYPES = %w[question_ready question_display].freeze
  REWIND_TYPES = %w[video_skip video_seek].freeze
  RELEVANT_TYPES = (OPEN_TYPES + REWIND_TYPES + %w[answer_submit]).freeze

  # events: 1セッション分のイベント
  # questions: [{ id:, time_position: }]
  # 戻り値: 問題の表示ごとの Hash の配列
  def detect(events, questions)
    sorted = events.select { |e| RELEVANT_TYPES.include?(field(e, :event_type)) }
                   .sort_by { |e| [ field(e, :session_elapsed).to_f, field(e, :id).to_i ] }

    windows = []
    current = nil   # 表示中（未回答）の問題
    last_answered = nil  # 直前に回答した問題（回答後の見直しを数える）

    sorted.each do |e|
      type = field(e, :event_type)
      elapsed = field(e, :session_elapsed).to_f
      data = parse_data(field(e, :additional_data))

      case type
      when *OPEN_TYPES
        qid = data["questionId"]&.to_i || match_question(field(e, :video_time), questions)
        # ボタン方式の question_ready → question_display は同じ表示（ここで問題文が見える）
        if current && (qid.nil? || current[:question_id].nil? || current[:question_id] == qid)
          current[:revealed_at] ||= elapsed if type == "question_display"
          next
        end

        if current
          current[:status] = "unanswered"
          windows << current
        end
        current = new_window(qid, questions, elapsed, field(e, :video_time))
        current[:revealed_at] = elapsed if type == "question_display"
        last_answered = nil
      when "answer_submit"
        next unless current
        current[:answered_at] = elapsed
        current[:status] = "answered"
        windows << current
        last_answered = current
        current = nil
      else
        rewind = rewind_from(data)
        next unless rewind
        rewind[:at] = elapsed
        if current && current[:revealed_at].nil?
          current[:before_reveal] << rewind
        elsif current
          current[:during] << rewind
        elsif last_answered && elapsed - last_answered[:answered_at] <= AFTER_ANSWER_WINDOW
          last_answered[:after] << rewind
        end
      end
    end

    if current
      current[:status] = "unanswered"
      windows << current
    end

    windows.map { |w| summarize(w) }
  end

  def new_window(qid, questions, elapsed, video_time)
    q = questions.find { |x| x[:id] == qid }
    {
      question_id: qid,
      question_time: q ? q[:time_position] : nil,
      shown_at: elapsed,
      shown_video_time: video_time&.to_f,
      revealed_at: nil,
      answered_at: nil,
      status: nil,
      before_reveal: [],
      during: [],
      after: []
    }
  end

  def summarize(w)
    during = w[:during]
    {
      question_id: w[:question_id],
      question_time: w[:question_time],
      shown_at: w[:shown_at],
      revealed_at: w[:revealed_at],
      shown_video_time: w[:shown_video_time],
      answered_at: w[:answered_at],
      answered: w[:status] == "answered",
      during_count: during.size,
      during_total_sec: during.sum { |r| r[:amount] }.round(1),
      during_earliest_to: during.map { |r| r[:to] }.min,
      first_rewind_delay: during.first ? (during.first[:at] - (w[:revealed_at] || w[:shown_at])).round(1) : nil,
      before_reveal_count: w[:before_reveal].size,
      after_count: w[:after].size,
      rewinds: during,
      after_rewinds: w[:after]
    }
  end

  # 後退シークなら { from:, to:, amount: }、それ以外は nil
  def rewind_from(data)
    return nil unless data.key?("from") && data.key?("to")
    from = data["from"].to_f
    to = data["to"].to_f
    return nil unless to < from
    { from: from.round(1), to: to.round(1), amount: (from - to).round(1) }
  end

  def match_question(video_time, questions)
    return nil if video_time.nil? || questions.empty?
    vt = video_time.to_f
    best = questions.min_by { |q| (q[:time_position].to_f - vt).abs }
    (best[:time_position].to_f - vt).abs <= QUESTION_MATCH_TOLERANCE ? best[:id] : nil
  end

  # additional_data は Hash・JSON 文字列・二重にエンコードされた JSON 文字列のどれでも来うる
  def parse_data(value)
    2.times do
      break unless value.is_a?(String)
      value = (JSON.parse(value) rescue nil)
    end
    value.is_a?(Hash) ? value : {}
  end

  def field(e, name)
    e.is_a?(Hash) ? (e[name] || e[name.to_s]) : e.public_send(name)
  end
end
