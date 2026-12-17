class VideoManagementController < ApplicationController
  before_action :authenticate_user!
  before_action :set_video, except: [ :delete_sessions, :get_chart_data ]
  before_action :check_management_permission, except: [ :save_session_data, :save_gaze_samples, :delete_sessions, :get_chart_data ]

  def analytics
    @questions = @video.questions.includes(:user_responses, :options).order(:time_position)
    @user_responses = @video.user_responses.includes(:user, :question).order(:created_at)

    # 統計データを計算（DBレベルで集計）
    @total_responses = @video.user_responses.count
    @unique_users = @video.user_responses.joins(:user).distinct.count(:user_id)
    @correct_responses = @video.user_responses.where(is_correct: true).count
    @accuracy_rate = @total_responses > 0 ? (@correct_responses.to_f / @total_responses * 100).round(1) : 0

    # 学習セッション統計（DBレベル）
    @total_sessions = @video.learning_sessions.count
    @completed_sessions = @video.learning_sessions.where.not(session_end_time: nil).count

    # セッション統計は必要に応じて計算（全ロードではなく）
    completed_sessions_relation = @video.learning_sessions.where.not(session_end_time: nil)
    if completed_sessions_relation.exists?
      # 計算用に限定範囲で取得
      durations = completed_sessions_relation.limit(1000).map do |session|
        (session.session_end_time - session.session_start_time).to_i
      end
      @average_session_duration = durations.sum.to_f / durations.length
    else
      @average_session_duration = nil
    end

    @average_final_score = @video.learning_sessions.where.not(final_score: nil).average(:final_score)

    # 動画操作統計（1分以上のセッションのみ）- 限定的に取得
    valid_sessions = @video.learning_sessions
      .where.not(session_end_time: nil)
      .limit(1000)  # DB レベルで最初の 1000 セッションのみ取得
      .select { |session| session.duration >= 60 }

    if valid_sessions.any?
      total_pause = 0
      total_forward_seek = 0
      total_backward_seek = 0
      total_playback_rate_change = 0

      valid_sessions.each do |session|
        stats = session.video_operation_stats
        total_pause += stats[:pause_count]
        total_forward_seek += stats[:forward_seek_count]
        total_backward_seek += stats[:backward_seek_count]
        total_playback_rate_change += stats[:playback_rate_change_count]
      end

      count = valid_sessions.count.to_f
      @avg_pause_count = (total_pause / count).round(1)
      @avg_forward_seek_count = (total_forward_seek / count).round(1)
      @avg_backward_seek_count = (total_backward_seek / count).round(1)
      @avg_playback_rate_change_count = (total_playback_rate_change / count).round(1)
    else
      @avg_pause_count = 0
      @avg_forward_seek_count = 0
      @avg_backward_seek_count = 0
      @avg_playback_rate_change_count = 0
    end

    # 問題別の統計
    @question_stats = @questions.map do |question|
      responses = question.user_responses.includes(:user)
      correct_count = responses.where(is_correct: true).count
      total_count = responses.count
      avg_time = responses.average(:response_time)
      # 反応時間は「問題を表示」ボタン方式で回答されたものだけが持つ（従来方式は nil）
      avg_reaction = responses.average(:reaction_time)

      {
        question: question,
        total_responses: total_count,
        correct_responses: correct_count,
        accuracy_rate: total_count > 0 ? (correct_count.to_f / total_count * 100).round(1) : 0,
        average_response_time: avg_time ? (avg_time / 1000.0).round(1) : 0,
        average_reaction_time: avg_reaction ? (avg_reaction / 1000.0).round(1) : nil,
        reaction_responses: responses.where.not(reaction_time: nil).count
      }
    end

    @show_gaze_chart = @video.record_gaze? ||
                       GazeSample.joins(:learning_session).where(learning_sessions: { video_id: @video.id }).exists?

    # セッション履歴表示用：最初の 100 セッションのみ取得（メモリ効率化）
    # timestamp_events は先読みしない（この画面ではセッションごとに個別に数える・絞り込むため、
    # 先読みすると全イベントを二重にメモリへ載せることになる）
    @learning_sessions = @video.learning_sessions
      .includes(:user)
      .order(session_start_time: :desc)
      .limit(1000)

    # グラフ用データを準備（メモリ節約のため空配列で初期化）
    # 実際のデータは AJAX で get_chart_data アクションから動的に取得する
    @score_timeline_data = []
    @video_operations_markers = []
    @response_time_markers = []
    @video_operations_map_data = []
    @user_operations_map_data = []
    @response_data = []

    # ユーザー別平均スコアデータ（初期ロード時に計算）
    user_scores = @video.learning_sessions
      .where.not(final_score: nil)
      .limit(500)
      .includes(:user)
      .group_by(&:user)
      .map do |user, sessions|
        scores = sessions.map(&:final_score).compact
        {
          user: user.email.split("@").first,
          avg_score: scores.any? ? (scores.sum.to_f / scores.length).round(1) : 0,
          session_count: sessions.count
        }
      end.sort_by { |data| -data[:avg_score] }

    @user_score_data = {
      labels: user_scores.map { |d| d[:user] },
      values: user_scores.map { |d| d[:avg_score] },
      counts: user_scores.map { |d| d[:session_count] }
    }

    # グラフ初期化用データを準備
    # 集計に使う列だけを読む（説明文などを省いてメモリを抑える。受講者が多い動画で本番サーバーのメモリ上限を超えないように）
    limited_sessions = @video.learning_sessions.limit(500).to_a
    all_events = TimestampEvent
      .where(learning_session_id: limited_sessions.map(&:id))
      .select(:id, :learning_session_id, :timestamp, :session_elapsed, :video_time, :event_type, :additional_data, :concentration_score)
      .order(:learning_session_id, :id)
      .to_a
    session_group_map = limited_sessions.each_with_object({}) { |s, h| h[s.id] = s.session_group }

    # 時間帯別活動量データ（初期ロード時に計算）
    hourly_events = all_events.group_by { |e| e.timestamp.hour rescue 0 }
    @hourly_activity_data = {
      labels: (0..23).to_a,
      values: (0..23).map { |hour| hourly_events[hour]&.count || 0 }
    }

    # 動画時間別イベント密度データ（初期ロード時に計算）
    video_time_events = all_events.select { |e| e.video_time && e.video_time > 0 }
    time_buckets = video_time_events.group_by { |e| (e.video_time / 30).floor * 30 }
    @video_time_density_data = time_buckets.map do |time, events|
      {
        x: time,
        y: events.count,
        label: "#{time}s - #{time + 30}s"
      }
    end.sort_by { |d| d[:x] }

    # 一時停止ヒートマップ: video_pause→video_play ペアから区間ごとの停止時間を算出
    pause_bucket_size = 30
    pause_buckets = Hash.new { |h, k| h[k] = { count: 0, total_seconds: 0.0 } }
    pause_durations_list = []
    raw_pauses = []  # フロントエンドでのリビン用に生データも保持

    all_events.group_by(&:learning_session_id).each_value do |session_events|
      pause_play = session_events
        .select { |e| e.event_type == "video_pause" || e.event_type == "video_play" }
        .sort_by { |e| e.session_elapsed.to_f }

      last_pause = nil
      pause_play.each do |event|
        if event.event_type == "video_pause"
          last_pause = event
        elsif event.event_type == "video_play" && last_pause
          dur = event.session_elapsed.to_f - last_pause.session_elapsed.to_f
          if dur >= 3 && dur <= 600
            bucket_key = (last_pause.video_time.to_f / pause_bucket_size).floor * pause_bucket_size
            pause_buckets[bucket_key][:count] += 1
            pause_buckets[bucket_key][:total_seconds] += dur
            pause_durations_list << dur
            raw_pauses << { vt: last_pause.video_time.to_f.round(1), dur: dur.round(1), g: session_group_map[last_pause.learning_session_id] }
          end
          last_pause = nil
        end
      end
    end

    histogram_defs = [
      [ "3〜15秒", 3, 15 ], [ "15〜30秒", 15, 30 ], [ "30〜60秒", 30, 60 ],
      [ "1〜2分", 60, 120 ], [ "2〜5分", 120, 300 ], [ "5〜10分", 300, 600 ]
    ]
    @pause_heatmap_data = {
      heatmap: pause_buckets.map do |time, data|
        minutes = time / 60
        seconds = (time % 60).to_s.rjust(2, "0")
        {
          time: time,
          label: "#{minutes}:#{seconds}",
          pause_count: data[:count],
          total_duration: data[:total_seconds].round(1),
          avg_duration: data[:count] > 0 ? (data[:total_seconds] / data[:count]).round(1) : 0
        }
      end.sort_by { |d| d[:time] },
      histogram: {
        labels: histogram_defs.map { |label, _min, _max| label },
        values: histogram_defs.map { |_label, min, max| pause_durations_list.count { |d| d >= min && d < max } }
      },
      total_pauses: pause_durations_list.size,
      total_pause_time: pause_durations_list.sum.round(1),
      raw_pauses: raw_pauses
    }

    # 「？」ボタン: confusion_mark（押した再生位置）を30秒ごとに集計し、confusion_comment（任意コメント）を一覧にする
    confusion_bucket_size = 30
    confusion_marks = all_events.select { |e| e.event_type == "confusion_mark" && e.video_time }
    confusion_buckets = confusion_marks.group_by { |e| (e.video_time.to_f / confusion_bucket_size).floor * confusion_bucket_size }
    confusion_rows = confusion_buckets.map do |time, events|
      {
        time: time,
        label: "#{time / 60}:#{(time % 60).to_s.rjust(2, "0")}",
        range_label: "#{time / 60}:#{(time % 60).to_s.rjust(2, "0")}〜#{(time + confusion_bucket_size) / 60}:#{((time + confusion_bucket_size) % 60).to_s.rjust(2, "0")}",
        count: events.size,
        learners: events.map(&:learning_session_id).uniq.size
      }
    end.sort_by { |d| d[:time] }

    comment_events = TimestampEvent
      .joins(learning_session: :user)
      .where(learning_sessions: { video_id: @video.id }, event_type: "confusion_comment")
      .includes(learning_session: :user)
      .order(:timestamp)
      .limit(500)
    confusion_comments = comment_events.filter_map do |e|
      data = JSON.parse(e.additional_data.to_s) rescue {}
      text = data["comment"].to_s.strip
      next if text.empty?
      vt = (data["markVideoTime"] || e.video_time).to_f
      user = e.learning_session.user
      {
        video_time: vt,
        label: "#{(vt / 60).floor}:#{(vt % 60).floor.to_s.rjust(2, "0")}",
        user: user.name.presence || user.email,
        comment: text
      }
    end.sort_by { |c| c[:video_time] }

    # 押した前後を集中度（5秒ごとのスコア）の計算から外した結果（「？」を押したセッションだけ）
    marked_session_ids = confusion_marks.map(&:learning_session_id).uniq
    exclusion_summaries = all_events
      .select { |e| marked_session_ids.include?(e.learning_session_id) }
      .group_by(&:learning_session_id)
      .values
      .map { |events| ConfusionExclusion.score_summary(events) }
    excl_total = exclusion_summaries.sum { |s| s[:total] }
    excl_kept = exclusion_summaries.sum { |s| s[:kept] }
    confusion_exclusion = ConfusionExclusion.settings.merge(
      sessions: exclusion_summaries.size,
      total_scores: excl_total,
      excluded_scores: excl_total - excl_kept,
      excluded_seconds: exclusion_summaries.sum { |s| s[:intervals].sum { |a, b| b - a } }.round(1),
      average_all: excl_total > 0 ? (exclusion_summaries.sum { |s| s[:sum_all] } / excl_total).round(1) : nil,
      average_kept: excl_kept > 0 ? (exclusion_summaries.sum { |s| s[:sum_kept] } / excl_kept).round(1) : nil
    )

    @confusion_data = {
      enabled: @video.confusion_button?,
      total_marks: confusion_marks.size,
      total_learners: confusion_marks.map(&:learning_session_id).uniq.size,
      buckets: confusion_rows,
      top_buckets: confusion_rows.sort_by { |d| [ -d[:learners], -d[:count], d[:time] ] }.first(5),
      comments: confusion_comments,
      # ヒストグラムを区間幅（10/30/60秒）を変えて描くための生データ: [再生位置(秒), セッションID]
      mark_times: confusion_marks.map { |e| [ e.video_time.to_f.round(1), e.learning_session_id ] },
      video_length: @video.duration.to_i,
      exclusion: confusion_exclusion
    }

    # 視聴完了ボタン: watch_complete（押した記録と再生した割合）と post_test_open（視聴後テストを開いた）をセッションごとにまとめる
    parse_event_data = lambda do |e|
      d = e.additional_data
      d = (JSON.parse(d) rescue {}) if d.is_a?(String)
      d.is_a?(Hash) ? d : {}
    end
    wc_events = TimestampEvent
      .joins(:learning_session)
      .where(learning_sessions: { video_id: @video.id }, event_type: %w[watch_complete post_test_open])
      .includes(learning_session: :user)
      .order(:timestamp)
      .limit(5000)
    watch_rows = wc_events.group_by(&:learning_session_id).filter_map do |session_id, events|
      complete = events.find { |e| e.event_type == "watch_complete" }
      opened = events.any? { |e| e.event_type == "post_test_open" }
      next unless complete || opened
      data = complete ? parse_event_data.call(complete) : {}
      user = events.first.learning_session.user
      ratio = data["watchedRatio"]
      {
        session_id: session_id,
        user: user.name.presence || user.email,
        completed_at: complete&.timestamp,
        watched_percent: ratio.nil? ? nil : (ratio.to_f * 100).round,
        reached_end: data["reachedEnd"],
        opened_test: opened
      }
    end.sort_by { |r| r[:completed_at] || Time.at(0) }

    @watch_complete_data = {
      enabled: @video.watch_complete_button?,
      post_test_url: @video.post_test_url,
      total_sessions: @total_sessions,
      completed: watch_rows.count { |r| r[:completed_at] },
      opened_test: watch_rows.count { |r| r[:opened_test] },
      rows: watch_rows
    }

    # 問題表示時の巻き戻し（2026WINFの指摘）: 問題文が出てから回答するまでの後退シーク
    # 判定のしかたは app/lib/question_rewind_detector.rb を参照（読み取りのみ）
    rewind_rows = question_rewind_rows
    rewind_known = rewind_rows.select { |r| r[:question_id] }
    rewind_question_stats = @questions.map do |q|
      rows = rewind_known.select { |r| r[:question_id] == q.id }
      rewound = rows.select { |r| r[:during_count] > 0 }
      not_rewound = rows - rewound
      accuracy = lambda do |list|
        judged = list.reject { |r| r[:is_correct].nil? }
        judged.empty? ? nil : (judged.count { |r| r[:is_correct] }.to_f / judged.size * 100).round(1)
      end
      {
        question: q,
        label: "#{q.time_position.to_i / 60}:#{(q.time_position.to_i % 60).to_s.rjust(2, "0")}",
        shown: rows.size,
        rewound: rewound.size,
        rewound_percent: rows.empty? ? nil : (rewound.size.to_f / rows.size * 100).round(1),
        avg_rewind_sec: rewound.empty? ? nil : (rewound.sum { |r| r[:during_total_sec] } / rewound.size).round(1),
        accuracy_rewound: accuracy.call(rewound),
        accuracy_not_rewound: accuracy.call(not_rewound),
        judged_rewound: rewound.count { |r| !r[:is_correct].nil? },
        judged_not_rewound: not_rewound.count { |r| !r[:is_correct].nil? }
      }
    end
    rewind_list = rewind_known.flat_map do |r|
      r[:rewinds].map do |rw|
        { user: r[:user_label], question_label: r[:question_label], delay: (rw[:at] - (r[:revealed_at] || r[:shown_at])).round(1),
          from: rw[:from], to: rw[:to], amount: rw[:amount], is_correct: r[:is_correct] }
      end
    end
    @question_rewind_data = {
      windows: rewind_known.size,
      rewound_windows: rewind_known.count { |r| r[:during_count] > 0 },
      learners: rewind_known.map { |r| r[:user_id] }.uniq.size,
      rewound_learners: rewind_known.select { |r| r[:during_count] > 0 }.map { |r| r[:user_id] }.uniq.size,
      after_windows: rewind_known.count { |r| r[:after_count] > 0 },
      before_reveal_windows: rewind_known.count { |r| r[:before_reveal_count] > 0 },
      unmatched: rewind_rows.size - rewind_known.size,
      after_window_sec: QuestionRewindDetector::AFTER_ANSWER_WINDOW.to_i,
      questions: rewind_question_stats,
      list: rewind_list.sort_by { |x| [ x[:question_label].to_s, x[:user].to_s ] }.first(300),
      list_total: rewind_list.size
    }

    # スキップ分析: video_skip/video_seek の additional_data から from/to を取得
    skip_bucket_size = 30
    skipped_over_buckets = Hash.new(0)
    skip_dest_buckets    = Hash.new(0)
    skip_source_buckets  = Hash.new(0)
    backward_buckets     = Hash.new(0)
    raw_skips            = []
    total_skipped_video_time = 0.0

    all_events.select { |e| e.event_type == "video_skip" || e.event_type == "video_seek" }.each do |event|
      additional = event.additional_data
      additional = JSON.parse(additional) rescue nil if additional.is_a?(String)
      next unless additional.is_a?(Hash)

      from = additional["from"].to_f
      to   = additional["to"].to_f
      next if from == to

      if to > from
        amt = (to - from).round(1)
        fb = (from / skip_bucket_size).floor * skip_bucket_size
        tb = (to   / skip_bucket_size).floor * skip_bucket_size
        fb.step(tb, skip_bucket_size) { |b| skipped_over_buckets[b] += 1 }
        skip_source_buckets[fb] += 1
        skip_dest_buckets[tb]   += 1
        total_skipped_video_time += amt
        raw_skips << { from: from.round(1), to: to.round(1), amt: amt, dir: "forward", g: session_group_map[event.learning_session_id] }
      else
        amt = (from - to).round(1)
        backward_buckets[(to / skip_bucket_size).floor * skip_bucket_size] += 1
        raw_skips << { from: from.round(1), to: to.round(1), amt: amt, dir: "backward", g: session_group_map[event.learning_session_id] }
      end
    end

    skip_hist_defs = [
      [ "〜5秒", 0, 5 ], [ "5〜15秒", 5, 15 ], [ "15〜30秒", 15, 30 ],
      [ "30〜60秒", 30, 60 ], [ "1〜2分", 60, 120 ], [ "2分〜", 120, Float::INFINITY ]
    ]
    forward_skips = raw_skips.select { |s| s[:dir] == "forward" }

    build_skip_buckets = lambda do |hash|
      hash.map do |time, count|
        min = time / 60; sec = (time % 60).to_s.rjust(2, "0")
        { time: time, label: "#{min}:#{sec}", count: count }
      end.sort_by { |d| d[:time] }
    end

    @skip_heatmap_data = {
      skipped_over:      build_skip_buckets.call(skipped_over_buckets),
      skip_sources:      build_skip_buckets.call(skip_source_buckets),
      skip_destinations: build_skip_buckets.call(skip_dest_buckets),
      backward_seeks:    build_skip_buckets.call(backward_buckets),
      histogram: {
        labels: skip_hist_defs.map { |l, _min, _max| l },
        values: skip_hist_defs.map { |_l, min, max| forward_skips.count { |s| s[:amt] >= min && s[:amt] < max } }
      },
      raw_skips: raw_skips,
      total_forward_skips:   forward_skips.size,
      total_backward_seeks:  raw_skips.count { |s| s[:dir] == "backward" },
      total_skipped_seconds: total_skipped_video_time.round(1)
    }

    # 動画操作マップデータ（一時停止・スキップの位置）- 全体
    video_operations = all_events.select { |e|
      e.video_time && e.video_time > 0 &&
      e.event_type && (e.event_type.include?("pause") || e.event_type.include?("seek") || e.event_type.include?("skip"))
    }

    operation_buckets = video_operations.group_by { |e| (e.video_time / 10).floor * 10 }

    response_events = all_events.select { |e|
      e.event_type && e.video_time && e.video_time > 0 &&
      (e.event_type == "response_quick" || e.event_type == "response_normal" || e.event_type == "response_slow")
    }
    response_buckets = response_events.group_by { |e| (e.video_time / 10).floor * 10 }

    @video_operations_map_data = operation_buckets.map do |time, events|
      pause_count = events.count { |e| e.event_type&.include?("pause") }
      seek_count = events.count { |e| e.event_type&.include?("seek") || e.event_type&.include?("skip") }
      response_count = response_buckets[time]&.count || 0
      minutes = time / 60
      seconds = (time % 60).to_s.rjust(2, "0")
      {
        time: time,
        label: "#{minutes}:#{seconds}",
        pause: pause_count,
        seek: seek_count,
        response: response_count,
        total: events.count + response_count
      }
    end

    # 操作がない時間帯でも回答がある場合は追加
    response_buckets.each do |time, events|
      unless @video_operations_map_data.any? { |d| d[:time] == time }
        minutes = time / 60
        seconds = (time % 60).to_s.rjust(2, "0")
        @video_operations_map_data << {
          time: time,
          label: "#{minutes}:#{seconds}",
          pause: 0,
          seek: 0,
          response: events.count,
          total: events.count
        }
      end
    end

    @video_operations_map_data.sort_by! { |d| d[:time] }

    # ユーザー別の動画操作マップ
    @user_operations_map_data = @learning_sessions.map do |session|
      # 種別と再生位置だけを読む（レコードを作らない）
      user_ops = session.timestamp_events
        .where.not(video_time: nil)
        .where("video_time > 0")
        .pluck(:event_type, :video_time)
        .select { |type, _vt| type && (type.include?("pause") || type.include?("seek") || type.include?("skip")) }
        .map { |type, vt| Struct.new(:event_type, :video_time).new(type, vt) }

      next nil if user_ops.empty?

      ops_by_time = user_ops.group_by { |e| (e.video_time / 10).floor * 10 }
      {
        label: "#{session.user.email.split('@').first} (#{session.session_start_time.strftime('%m/%d %H:%M')} ID:#{session.id})",
        session_id: session.id,
        data: ops_by_time.map do |time, events|
          {
            x: time,
            y: events.count,
            pause: events.count { |e| e.event_type&.include?("pause") },
            seek: events.count { |e| e.event_type&.include?("seek") || e.event_type&.include?("skip") }
          }
        end.sort_by { |d| d[:x] }
      }
    end.compact
  end

  def session_detail
    learning_session = @video.learning_sessions.find(params[:session_id])
    events = learning_session.timestamp_events

    chart_data = prepare_chart_data(events)

    render json: chart_data
  end

  # AJAX: グラフデータを段階的に取得
  def get_chart_data
    @video = Video.find(params[:video_id])

    # 権限チェック
    unless current_user.can_manage_video?(@video)
      render json: { error: "管理権限がありません" }, status: :forbidden
      return
    end

    chart_type = params[:chart_type] || "score_timeline"
    # ⚠️ メモリ効率化: @learning_sessions は不要時は読み込まない（chart_type で必要な場合のみロード）

    case chart_type
    when "score_timeline"
      # チャンク分割でメモリ効率化（512MB 制約対応）
      # ⚠️ 重要: 全データをメモリロードせず、DBレベルで計数・パジネーション処理
      session_page = (params[:session_page] || 0).to_i
      sessions_per_page = 5  # 1リクエストで5セッション分のみ

      # DB側で集中度スコアを持つセッションのみを取得（メモリ効率化）
      sessions_with_scores = @video.learning_sessions
        .joins(:timestamp_events)
        .where.not(timestamp_events: { concentration_score: nil })
        .distinct
        .order("learning_sessions.session_start_time DESC")

      total_sessions = sessions_with_scores.count
      total_pages = (total_sessions + sessions_per_page - 1) / sessions_per_page

      # DBレベルでLIMIT/OFFSETを使用してデータを取得（メモリ効率的）
      offset = session_page * sessions_per_page
      paginated_sessions = sessions_with_scores
        .limit(sessions_per_page)
        .offset(offset)
        .includes(:user, :timestamp_events)

      @score_timeline_data = paginated_sessions.map do |session|
        events = session.timestamp_events.where.not(concentration_score: nil).order(:session_elapsed)
        next unless events.any?  # データがない場合はスキップ

        region_at = gaze_region_lookup(session)
        # 「？」ボタンを押した前後の5秒スコアは、ボタン操作で視線が動いた分なので外す（ConfusionExclusion）
        confusion_intervals = ConfusionExclusion.intervals(session.timestamp_events.where(event_type: ConfusionExclusion::EVENT_TYPES))
        events = events.reject { |e| ConfusionExclusion.excluded_score_event?(e, confusion_intervals) }
        {
          label: "#{session.user.email.split('@').first} (#{session.session_start_time.strftime('%m/%d')} ID:#{session.id})",
          # r: その時点の直前5秒間に見ていた領域（center / inside / outside / none）。視線の記録がないセッションは nil
          data: events.map { |e| { x: e.session_elapsed.round(1), y: e.concentration_score, video_time: e.video_time, r: region_at&.call(e.session_elapsed) } },
          session_id: session.id,
          user_id: session.user_id,
          user_email: session.user.email,
          response_markers: {
            quick: session.timestamp_events.where(event_type: "response_quick").map { |e|
              {
                time: e.session_elapsed,
                video_time: e.video_time,
                description: e.description,
                response_time: ((JSON.parse(e.additional_data)["responseTime"] rescue nil))
              }
            },
            normal: session.timestamp_events.where(event_type: "response_normal").map { |e|
              {
                time: e.session_elapsed,
                video_time: e.video_time,
                description: e.description,
                response_time: ((JSON.parse(e.additional_data)["responseTime"] rescue nil))
              }
            },
            slow: session.timestamp_events.where(event_type: "response_slow").map { |e|
              {
                time: e.session_elapsed,
                video_time: e.video_time,
                description: e.description,
                response_time: ((JSON.parse(e.additional_data)["responseTime"] rescue nil))
              }
            },
            # 速い問題確認・問題パネルを見た（ツールチップに詳細を出すため additional_data も渡す）
            quick_check: session.timestamp_events.where(event_type: "quick_question_check").where.not(video_time: nil).map { |e|
              { time: e.session_elapsed, video_time: e.video_time, description: e.description, details: (JSON.parse(e.additional_data) rescue {}) }
            },
            # 「問題を表示」ボタンを押した時刻（ボタン方式の動画のみ）
            question_reveal: session.timestamp_events.where(event_type: "question_reveal").where.not(video_time: nil).map { |e|
              { time: e.session_elapsed, video_time: e.video_time, description: e.description, details: (JSON.parse(e.additional_data) rescue {}) }
            },
            question_gaze: session.timestamp_events.where(event_type: "question_gaze").where.not(video_time: nil).map { |e|
              { time: e.session_elapsed, video_time: e.video_time, description: e.description, details: (JSON.parse(e.additional_data) rescue {}) }
            },
            # 「？」ボタンを押した時刻（コメント本文はグラフに出さず、分析画面の「？」ボタンタブで一覧表示）
            confusion: session.timestamp_events.where(event_type: "confusion_mark").where.not(video_time: nil).map { |e|
              { time: e.session_elapsed, video_time: e.video_time, description: e.description }
            }
          },
          video_operations: {
            skip: session.timestamp_events.where("event_type LIKE ?", "%skip%").or(session.timestamp_events.where("event_type LIKE ?", "%seek%")).map { |e|
              {
                time: e.session_elapsed,
                video_time: e.video_time,
                description: e.description,
                operation: e.event_type
              }
            },
            pause: session.timestamp_events.where("event_type LIKE ?", "%pause%").or(session.timestamp_events.where("event_type LIKE ?", "%stop%")).map { |e|
              {
                time: e.session_elapsed,
                video_time: e.video_time,
                description: e.description,
                operation: e.event_type
              }
            },
            other: session.timestamp_events.where("event_type LIKE ?", "%video%").where.not("event_type LIKE ? OR event_type LIKE ? OR event_type LIKE ? OR event_type LIKE ?", "%skip%", "%seek%", "%pause%", "%stop%").map { |e|
              {
                time: e.session_elapsed,
                video_time: e.video_time,
                description: e.description,
                operation: e.event_type
              }
            }
          }
        }
      end.compact

      render json: {
        data: @score_timeline_data,
        pagination: {
          current_page: session_page,
          total_pages: total_pages,
          total_sessions: total_sessions,
          sessions_per_page: sessions_per_page,
          has_next: session_page < total_pages - 1
        }
      }

    when "response_data"
      # チャンク分割でメモリ効率化（512MB 制約対応）
      # ⚠️ 重要: 全データをメモリロードせず、DBレベルでパジネーション処理
      response_page = (params[:response_page] || 0).to_i
      responses_per_page = 50  # 1リクエストで50件の回答のみ

      # DBレベルで全体件数を取得（高速）
      total_responses = @video.user_responses.count

      # DBレベルでLIMIT/OFFSETを使用してページ分割（メモリ効率的）
      offset = response_page * responses_per_page
      paginated_responses = @video.user_responses
        .includes(:user, :question)
        .limit(responses_per_page)
        .offset(offset)
        .order("created_at DESC")

      total_pages = (total_responses + responses_per_page - 1) / responses_per_page

      Rails.logger.info "[get_chart_data/response_data] ページ: #{response_page}/#{total_pages}, 件数: #{paginated_responses.count}/#{total_responses}"

      # セッション情報をハッシュで事前構築（マッチング高速化）
      # ⚠️ 対象ユーザーのセッションのみを読み込み
      user_ids = paginated_responses.map(&:user_id).uniq  # pluck → map に変更（LazyLoader 回避）
      sessions_by_user = @video.learning_sessions
        .where(user_id: user_ids)
        .to_a  # 明示的にメモリ読み込み（小規模なセッション群のみ）
        .group_by(&:user_id)

      @response_data = paginated_responses.map { |response|
        user_sessions = sessions_by_user[response.user_id] || []

        matching_session = user_sessions.find { |s|
          response_time = response.created_at
          session_start = s.session_start_time
          session_end = s.session_end_time || s.session_start_time + 24.hours
          response_time >= session_start && response_time <= session_end
        }

        unless matching_session
          if user_sessions.any?
            matching_session = user_sessions.max_by { |s| s.session_start_time }
          else
            next
          end
        end

        {
          session_id: matching_session.id,
          question_id: response.question_id,
          correct: response.is_correct?,
          response_time: response.response_time,
          user_id: response.user_id,
          user_email: response.user&.email
        }
      }.compact

      render json: {
        data: @response_data,
        pagination: {
          current_page: response_page,
          total_pages: total_pages,
          total_responses: total_responses,
          responses_per_page: responses_per_page,
          has_next: response_page < total_pages - 1
        }
      }

    when "other_charts"
      # その他のグラフデータを一括取得（eventDistribution, hourlyActivity など）
      @learning_sessions = @video.learning_sessions.includes(:user, :timestamp_events).order(:session_start_time)
      prepare_analytics_chart_data

      render json: {
        event_distribution_data: @event_distribution_data,
        hourly_activity_data: @hourly_activity_data,
        user_score_data: @user_score_data,
        video_time_density_data: @video_time_density_data,
        video_operations_map_data: @video_operations_map_data,
        user_operations_map_data: @user_operations_map_data
      }

    else
      # デフォルト：既存の prepare_analytics_chart_data で後方互換性を保つ
      @learning_sessions = @video.learning_sessions.includes(:user, :timestamp_events).order(:session_start_time)
      prepare_analytics_chart_data
      render json: {
        score_timeline: @score_timeline_data,
        video_operations_markers: @video_operations_markers,
        response_time_markers: @response_time_markers,
        event_distribution: @event_distribution_data,
        hourly_activity: @hourly_activity_data,
        user_operations_map: @user_operations_map_data
      }
    end
  rescue => e
    render json: { error: e.message }, status: :internal_server_error
  end

  def timeline
    # 分析画面と同じ基本データを取得
    @questions = @video.questions.includes(:user_responses, :options).order(:time_position)
    @user_responses = @video.user_responses.includes(:user, :question).order(:created_at)
    @learning_sessions = @video.learning_sessions.includes(:user, :timestamp_events).order(:session_start_time)

    # タイムライン表示用のデータを準備
    @sessions_with_events = @learning_sessions.includes(:timestamp_events, :user)
                                              .where.not(session_start_time: nil)
                                              .order(:session_start_time)

    # 全セッションの統合タイムライン
    @timeline_events = []

    @sessions_with_events.each do |session|
      session.timestamp_events.order(:timestamp).each do |event|
        @timeline_events << {
          session: session,
          event: event,
          user: session.user,
          formatted_time: event.timestamp.strftime("%Y/%m/%d %H:%M:%S"),
          session_elapsed: event.session_elapsed,
          video_time: event.video_time
        }
      end
    end

    # 時系列順にソート
    @timeline_events.sort_by! { |item| item[:event].timestamp }

    # ページング処理（最新100件）
    @timeline_events = @timeline_events.last(100) if @timeline_events.length > 100
  end

  def save_session_data
    begin
      Rails.logger.info "セッション保存開始 - ユーザー: #{current_user&.id || '未認証'}, 動画: #{@video.id}"

      unless current_user
        Rails.logger.error "セッション保存失敗: ユーザーが認証されていません"
        render json: { success: false, error: "ユーザー認証が必要です" }, status: 401
        return
      end

      # JSONパラメータまたはFormDataパラメータを処理
      session_data_param = params[:session_data]
      Rails.logger.info "受信データ長: #{session_data_param&.length}"

      session_data = if session_data_param.is_a?(String)
        JSON.parse(session_data_param)
      else
        JSON.parse(session_data_param)
      end

      # 既存セッションを探すか新規作成
      session_info = session_data["sessionInfo"]
      timestamp_log = session_data["timestampLog"]

      # セッションIDが提供されている場合は、現在のユーザーのセッションを使用
      if params[:session_id].present?
        learning_session = current_user.learning_sessions.find(params[:session_id])
        Rails.logger.info "既存セッションを使用: #{learning_session.id}"
      else
        # セッションIDが提供されていない場合は、find_or_create_byで新規作成
        learning_session = LearningSession.find_or_create_by(
          user: current_user,
          video: @video,
          session_start_time: Time.at(session_info["startTime"] / 1000)
        ) do |ls|
          ls.session_data = session_info
          ls.total_events = 0
        end
      end

      # セッション終了時刻と最終スコアを更新
      if session_info["endTime"]
        # session_dataに動画位置情報を含める
        updated_session_data = learning_session.session_data || {}
        updated_session_data["last_video_position"] = session_info["last_video_position"] if session_info["last_video_position"]

        # 最後のイベントから動画時刻を取得（session_end のアイドル時間を除外）
        last_video_time = 0.0
        last_session_elapsed = 0.0
        if timestamp_log.any?
          last_event = timestamp_log.reject { |e| e["eventType"] == "session_end" }.last || timestamp_log.last
          last_video_time = last_event["videoTime"].to_f
          last_session_elapsed = last_event["sessionElapsed"].to_f
        end

        # セッション更新：last_video_time カラムが存在する場合のみ設定
        update_attrs = {
          session_end_time: Time.at(session_info["endTime"] / 1000),
          final_score: session_data["finalScore"],
          total_events: timestamp_log.length,
          session_data: updated_session_data
        }

        # last_video_time カラムが存在する場合のみ設定
        if learning_session.has_attribute?(:last_video_time)
          update_attrs[:last_video_time] = last_video_time
          update_attrs[:last_session_elapsed] = last_session_elapsed
        end

        # カラム存在に関わらず session_data にも保存（フォールバック用）
        if last_video_time > 0
          update_attrs[:session_data] = updated_session_data.merge(
            "last_video_time" => last_video_time,
            "last_session_elapsed" => last_session_elapsed
          )
        else
          update_attrs[:session_data] = updated_session_data
        end

        learning_session.update!(update_attrs)
      else
        # セッションがまだ進行中の場合、最後の動画時刻と経過時間を更新
        if timestamp_log.any?
          last_event = timestamp_log.reject { |e| e["eventType"] == "session_end" }.last || timestamp_log.last
          update_attrs = { total_events: timestamp_log.length }
          update_attrs[:is_active] = true if learning_session.has_attribute?(:is_active)

          # last_video_time カラムが存在する場合のみ設定
          if learning_session.has_attribute?(:last_video_time)
            update_attrs[:last_video_time] = last_event["videoTime"].to_f
            update_attrs[:last_session_elapsed] = last_event["sessionElapsed"].to_f
          end

          learning_session.update!(update_attrs)
        end
      end

      # 重複チェック（ミリ秒 + イベント種別。秒単位で比べると同じ秒の別イベントが捨てられていた）
      index = SessionEventKeys.build_index(learning_session.timestamp_events.pluck(:timestamp, :event_type))

      # 新しいイベントのみをフィルタリング
      new_events = timestamp_log.filter_map do |event|
        ms = SessionEventKeys.ms_from_client(event["timestamp"])
        next if ms.nil?
        next if SessionEventKeys.duplicate?(index, ms, event["eventType"])
        SessionEventKeys.remember(index, ms, event["eventType"])
        [ ms, event ]
      end

      # バッチインサートで一括保存
      if new_events.any?
        events_to_insert = new_events.map do |ms, event|
          {
            learning_session_id: learning_session.id,
            timestamp: SessionEventKeys.time_from_ms(ms),
            session_elapsed: event["sessionElapsed"],
            video_time: event["videoTime"],
            event_type: event["eventType"],
            description: event["description"],
            concentration_score: event["concentrationScore"],
            video_state: event["videoState"],
            playback_rate: event["playbackRate"],
            additional_data: event.except("timestamp", "sessionElapsed", "videoTime", "eventType", "description", "concentrationScore", "videoState", "playbackRate").to_json,
            created_at: Time.current,
            updated_at: Time.current
          }
        end

        # 一括挿入
        TimestampEvent.insert_all(events_to_insert)
        Rails.logger.info "#{new_events.length}件の新しいタイムスタンプイベントを保存しました"
      end

      render json: { success: true, session_id: learning_session.id }
    rescue ActiveRecord::RecordNotFound => e
      # ブラウザはこのコードのときだけセッションを作り直す
      Rails.logger.warn "セッション保存: セッションが見つかりません (session_id=#{params[:session_id]}): #{e.message}"
      render json: { success: false, error_code: "session_not_found", error: e.message }, status: :not_found
    rescue JSON::ParserError, TypeError, NoMethodError => e
      Rails.logger.error "セッション保存: 受信データが不正です: #{e.class}: #{e.message}"
      render json: { success: false, error_code: "invalid_data", error: e.message }, status: :bad_request
    rescue => e
      # 一時的なエラー（DBのロックなど）。ブラウザは同じセッションのまま次の保存で再送する
      Rails.logger.error "セッションデータ保存エラー: #{e.class}: #{e.message}"
      render json: { success: false, error_code: "server_error", error: e.message }, status: :internal_server_error
    end
  end

  def add_manager
    if request.post?
      user = User.find_by(email: params[:user_email])

      if user
        if @video.video_managers.find_by(user: user)
          redirect_to video_management_analytics_path(video_id: @video), alert: "このユーザーは既に管理者です。"
        else
          @video.video_managers.create(user: user)
          redirect_to video_management_analytics_path(video_id: @video), notice: "管理者を追加しました。"
        end
      else
        redirect_to video_management_add_manager_path(video_id: @video), alert: "ユーザーが見つかりません。"
      end
    end
  end

  def export_session_detail
    require "csv"

    learning_session = @video.learning_sessions.find(params[:session_id])
    events = learning_session.timestamp_events
    ops = learning_session.video_operation_stats

    initial_score = 20
    final_score = learning_session.final_score || 0
    score_change = final_score - initial_score

    # イベント集計
    face_not_detected = events.where("event_type LIKE '%face_not_detected%' OR description LIKE '%顔未検出%'").count
    movement_stop = events.where("event_type LIKE '%movement_stop%' OR description LIKE '%目線停止%'").count
    center_gaze = events.where("event_type LIKE '%center_gaze%' OR description LIKE '%集中注視%'").count
    question_confirm = events.where("event_type LIKE '%question_confirm%' OR description LIKE '%問題確認%'").count
    quick_response = events.where("event_type LIKE '%quick_response%' OR description LIKE '%素早い回答%'").count
    response_delay = events.where("event_type LIKE '%response_delay%' OR description LIKE '%回答遅延%'").count
    note_input = events.where("event_type LIKE '%note%' OR description LIKE '%メモ%'").count
    question_display = events.where(event_type: "question_display").count

    # 問題回答統計
    question_ids = @video.questions.pluck(:id)
    user_responses = UserResponse.where(user: learning_session.user, question_id: question_ids)
    correct_count = user_responses.where(is_correct: true).count
    incorrect_count = user_responses.where(is_correct: false).count

    csv_data = "\uFEFF" + CSV.generate(headers: true, encoding: "UTF-8") do |csv|
      csv << [ "セッション詳細情報" ]
      csv << []
      csv << [ "項目", "値" ]
      csv << [ "セッションID", learning_session.id ]
      csv << [ "ユーザー名", learning_session.user.email ]
      csv << [ "ユーザーID", learning_session.user.id ]
      csv << [ "開始日時", learning_session.session_start_time.strftime("%Y-%m-%d %H:%M:%S") ]
      csv << [ "終了日時", learning_session.session_end_time&.strftime("%Y-%m-%d %H:%M:%S") || "進行中" ]
      csv << [ "セッション時間(秒)", learning_session.duration ]
      csv << [ "セッション時間(分)", learning_session.duration_in_minutes.round(1) ]
      csv << []
      csv << [ "スコア情報" ]
      csv << [ "初期スコア", initial_score ]
      csv << [ "最終スコア", final_score ]
      csv << [ "スコア変動", score_change > 0 ? "+#{score_change}" : score_change ]
      csv << []
      csv << [ "動画操作" ]
      csv << [ "一時停止回数", ops[:pause_count] ]
      csv << [ "早送り回数", ops[:forward_seek_count] ]
      csv << [ "巻き戻し回数", ops[:backward_seek_count] ]
      csv << [ "再生速度変更回数", ops[:playback_rate_change_count] ]
      csv << []
      csv << [ "学習行動イベント" ]
      csv << [ "顔未検出回数", face_not_detected ]
      csv << [ "目線停止回数", movement_stop ]
      csv << [ "集中注視回数", center_gaze ]
      csv << [ "問題確認回数", question_confirm ]
      csv << [ "素早い回答回数", quick_response ]
      csv << [ "回答遅延回数", response_delay ]
      csv << [ "メモ入力回数", note_input ]
      csv << []
      csv << [ "問題対応" ]
      csv << [ "問題表示回数", question_display ]
      csv << [ "正解回答数", correct_count ]
      csv << [ "誤答回数", incorrect_count ]
    end

    send_data csv_data, filename: "session_#{learning_session.id}_detail_#{Time.current.strftime('%Y%m%d')}.csv", type: "text/csv; charset=utf-8"
  end

  def export_session_events
    require "csv"

    learning_session = @video.learning_sessions.find(params[:session_id])
    events = learning_session.timestamp_events.order(:timestamp)

    csv_data = "\uFEFF" + CSV.generate(headers: true, encoding: "UTF-8") do |csv|
      csv << [
        "イベント番号", "タイムスタンプ", "セッション経過時間(秒)", "動画再生時間(秒)",
        "イベントタイプ", "説明", "スコア変動", "累積スコア", "追加データ"
      ]

      cumulative_score = 20

      events.each_with_index do |event, index|
        # スコア変動を計算
        score_change = 0
        if event.additional_data.is_a?(Hash) && event.additional_data["scoreChange"]
          score_change = event.additional_data["scoreChange"]
          cumulative_score += score_change
        elsif event.additional_data.is_a?(String)
          begin
            data = JSON.parse(event.additional_data)
            if data["scoreChange"]
              score_change = data["scoreChange"]
              cumulative_score += score_change
            end
          rescue JSON::ParserError
            # JSONパースエラーは無視
          end
        end

        additional_data_str = event.additional_data.is_a?(Hash) ? event.additional_data.to_json : event.additional_data.to_s

        csv << [
          index + 1,
          event.timestamp.strftime("%Y-%m-%d %H:%M:%S.%L"),
          event.session_elapsed&.round(1) || 0,
          event.video_time&.round(1) || 0,
          event.event_type,
          event.description,
          score_change != 0 ? (score_change > 0 ? "+#{score_change}" : score_change) : "",
          cumulative_score,
          additional_data_str
        ]
      end
    end

    send_data csv_data, filename: "session_#{learning_session.id}_events_#{Time.current.strftime('%Y%m%d')}.csv", type: "text/csv; charset=utf-8"
  end

  def set_video
    @video = Video.find(params[:video_id])
  end

  def check_management_permission
    unless current_user.can_manage_video?(@video)
      redirect_to root_path, alert: "この動画を管理する権限がありません。"
    end
  end

  def prepare_chart_data(events)
    # 「？」ボタンを押した前後の5秒スコアは集中度の推移から外す（ConfusionExclusion）
    confusion_intervals = ConfusionExclusion.intervals(events.where(event_type: ConfusionExclusion::EVENT_TYPES))
    {
      timeline: events.reject { |e| ConfusionExclusion.excluded_score_event?(e, confusion_intervals) }.map { |e|
        {
          x: e.session_elapsed,
          y: e.concentration_score,
          event: e.event_type,
          description: e.description,
          video_time: e.video_time
        }
      },
      score_changes: events.score_changes.map { |e|
        additional = e.additional_data
        additional = JSON.parse(additional) if additional.is_a?(String)

        {
          time: e.session_elapsed,
          score: e.concentration_score,
          change: additional&.dig("scoreChange") || 0,
          reason: e.description
        }
      },
      video_operations: events.video_operations.map { |e|
        {
          time: e.session_elapsed,
          operation: e.event_type,
          description: e.description,
          video_time: e.video_time
        }
      },
      interactions: events.interactions.map { |e|
        {
          time: e.session_elapsed,
          type: e.event_type,
          description: e.description
        }
      },
      response_markers: {
        quick: events.where(event_type: "response_quick").map { |e|
          {
            time: e.session_elapsed,
            video_time: e.video_time,
            description: e.description
          }
        },
        normal: events.where(event_type: "response_normal").map { |e|
          {
            time: e.session_elapsed,
            video_time: e.video_time,
            description: e.description
          }
        },
        slow: events.where(event_type: "response_slow").map { |e|
          {
            time: e.session_elapsed,
            video_time: e.video_time,
            description: e.description
          }
        }
      }
    }
  end

  def prepare_analytics_chart_data
    # ⚠️ メモリ効率化: 限定的に学習セッションを読み込み
    @learning_sessions = @video.learning_sessions
      .includes(:user, :timestamp_events)
      .limit(500)  # 最初の500セッションのみ処理
      .order(:session_start_time)

    # 全タイムスタンプイベントを取得（この動画のセッションのみ）
    all_events = @learning_sessions.where(video_id: @video.id)
                                   .joins(:timestamp_events)
                                   .includes(:timestamp_events, :user)
                                   .flat_map(&:timestamp_events)

    # 1. 集中スコア推移データ（セッション別）
    @score_timeline_data = @learning_sessions.where(video_id: @video.id).map do |session|
      events = session.timestamp_events.where.not(concentration_score: nil).order(:session_elapsed)
      # 「？」ボタンを押した前後の5秒スコアは外す（ConfusionExclusion）
      confusion_intervals = ConfusionExclusion.intervals(session.timestamp_events.where(event_type: ConfusionExclusion::EVENT_TYPES))
      events = events.reject { |e| ConfusionExclusion.excluded_score_event?(e, confusion_intervals) }
      {
        label: "#{session.user.email.split('@').first} (#{session.session_start_time.strftime('%m/%d')} ID:#{session.id})",
        data: events.map { |e| { x: e.session_elapsed.round(1), y: e.concentration_score, video_time: e.video_time } },
        session_id: session.id,
        user_id: session.user_id,
        user_email: session.user.email
      }
    end.select { |data| data[:data].any? }

    # 1-2. 動画操作マーカーデータ（セッション別）
    @video_operations_markers = @learning_sessions.where(video_id: @video.id).map do |session|
      video_events = session.timestamp_events
                           .where("event_type LIKE ?", "%video%")
                           .where.not(video_time: nil)
                           .order(:session_elapsed)

      pause_events = video_events.select { |e| e.event_type&.include?("pause") }
      skip_events = video_events.select { |e| e.event_type&.include?("skip") || e.event_type&.include?("seek") }
      other_events = video_events.reject { |e| e.event_type&.include?("pause") || e.event_type&.include?("skip") || e.event_type&.include?("seek") }

      {
        session_id: session.id,
        label: "#{session.user.email.split('@').first} (#{session.session_start_time.strftime('%m/%d')} ID:#{session.id})",
        pause: pause_events.map { |e| { x: e.session_elapsed.round(1), y: e.video_time, description: e.description } },
        skip: skip_events.map { |e| { x: e.session_elapsed.round(1), y: e.video_time, description: e.description } },
        other: other_events.map { |e| { x: e.session_elapsed.round(1), y: e.video_time, description: e.description } }
      }
    end

    # 1-3. 反応速度マーカーデータ（セッション別）
    @response_time_markers = @learning_sessions.where(video_id: @video.id).map do |session|
      response_events = session.timestamp_events
                              .where("event_type IN (?)", [ "response_quick", "response_normal", "response_slow" ])
                              .where.not(video_time: nil)
                              .order(:session_elapsed)

      Rails.logger.info "[反応速度デバッグ] セッション #{session.id}: 反応速度イベント数 = #{response_events.count}"

      quick_events = response_events.select { |e| e.event_type == "response_quick" }
      normal_events = response_events.select { |e| e.event_type == "response_normal" }
      slow_events = response_events.select { |e| e.event_type == "response_slow" }

      Rails.logger.info "[反応速度デバッグ] セッション #{session.id}: quick=#{quick_events.count}, normal=#{normal_events.count}, slow=#{slow_events.count}"

      # 速い問題確認イベントを取得
      quick_check_events = session.timestamp_events
                                  .where(event_type: "quick_question_check")
                                  .where.not(video_time: nil)
                                  .order(:session_elapsed)

      Rails.logger.info "[速い問題確認デバッグ] セッション #{session.id}: quick_check=#{quick_check_events.count}"

      # 問題パネルを見たイベント（キャリブレーション後の視線で判定）
      question_gaze_events = session.timestamp_events
                                    .where(event_type: "question_gaze")
                                    .where.not(video_time: nil)
                                    .order(:session_elapsed)

      # additional_dataをパースするヘルパー
      parse_response_time = lambda do |event|
        data = event.additional_data
        Rails.logger.debug "[反応速度デバッグ] イベント #{event.id}: additional_data型=#{data.class}, 値=#{data.inspect}"
        data = JSON.parse(data) if data.is_a?(String)
        response_time = data&.[]("responseTime")
        Rails.logger.debug "[反応速度デバッグ] イベント #{event.id}: responseTime=#{response_time}"
        response_time
      rescue => e
        Rails.logger.error "[反応速度デバッグ] パースエラー: #{e.message}"
        nil
      end

      # additional_dataを完全にパースするヘルパー（速い問題確認用）
      parse_additional_data = lambda do |event|
        data = event.additional_data
        data = JSON.parse(data) if data.is_a?(String)
        data
      rescue => e
        Rails.logger.error "[パースエラー] イベント #{event.id}: #{e.message}"
        {}
      end

      result = {
        session_id: session.id,
        label: "#{session.user.email.split('@').first} (#{session.session_start_time.strftime('%m/%d')} ID:#{session.id})",
        quick: quick_events.map { |e| { x: e.session_elapsed.round(1), y: e.video_time, description: e.description, response_time: parse_response_time.call(e) } },
        normal: normal_events.map { |e| { x: e.session_elapsed.round(1), y: e.video_time, description: e.description, response_time: parse_response_time.call(e) } },
        slow: slow_events.map { |e| { x: e.session_elapsed.round(1), y: e.video_time, description: e.description, response_time: parse_response_time.call(e) } },
        question_gaze: question_gaze_events.map { |e|
          { x: e.session_elapsed.round(1), y: e.video_time, description: e.description, details: parse_additional_data.call(e) }
        },
        quick_check: quick_check_events.map { |e|
          details = parse_additional_data.call(e)
          {
            x: e.session_elapsed.round(1),
            y: e.video_time,
            description: e.description,
            details: details  # 視線速度などの詳細情報を追加
          }
        }
      }

      Rails.logger.info "[反応速度デバッグ] セッション #{session.id}: マーカー生成完了 - quick: #{result[:quick].count}, normal: #{result[:normal].count}, slow: #{result[:slow].count}, quick_check: #{result[:quick_check].count}"
      result
    end

    # 2. イベントタイプ別分布データ
    event_counts = all_events.group_by(&:event_category).transform_values(&:count)
    @event_distribution_data = {
      labels: event_counts.keys.map(&:humanize),
      values: event_counts.values,
      colors: {
        "score" => "#28a745",
        "video" => "#6610f2",
        "interaction" => "#20c997",
        "question" => "#fd7e14",
        "other" => "#6c757d"
      }
    }

    # 3. 時間帯別活動量データ
    hourly_events = all_events.group_by { |e| e.timestamp.hour }
    @hourly_activity_data = {
      labels: (0..23).to_a,
      values: (0..23).map { |hour| hourly_events[hour]&.count || 0 }
    }

    # 4. ユーザー別平均スコアデータ
    user_scores = @learning_sessions.where(video_id: @video.id).group_by(&:user).map do |user, sessions|
      scores = sessions.map(&:final_score).compact
      {
        user: user.email.split("@").first,
        avg_score: scores.any? ? (scores.sum.to_f / scores.length).round(1) : 0,
        session_count: sessions.count
      }
    end.sort_by { |data| -data[:avg_score] }

    @user_score_data = {
      labels: user_scores.map { |d| d[:user] },
      values: user_scores.map { |d| d[:avg_score] },
      counts: user_scores.map { |d| d[:session_count] }
    }

    # 5. 動画時間 vs イベント密度データ
    video_time_events = all_events.select { |e| e.video_time && e.video_time > 0 }
    time_buckets = video_time_events.group_by { |e| (e.video_time / 30).floor * 30 } # 30秒単位
    @video_time_density_data = time_buckets.map do |time, events|
      {
        x: time,
        y: events.count,
        label: "#{time}s - #{time + 30}s"
      }
    end.sort_by { |d| d[:x] }

    # 6. 動画操作マップデータ（一時停止・スキップの位置）
    video_operations = all_events.select { |e|
      e.event_category == "video" &&
      e.video_time &&
      e.video_time > 0 &&
      (e.event_type&.include?("pause") || e.event_type&.include?("seek") || e.event_type&.include?("skip"))
    }

    # 全体の動画操作マップ
    operation_buckets = video_operations.group_by { |e| (e.video_time / 10).floor * 10 } # 10秒単位

    # 回答イベントも追加で集計
    response_events = all_events.select { |e|
      e.event_type &&
      e.video_time &&
      e.video_time > 0 &&
      (e.event_type == "response_quick" || e.event_type == "response_normal" || e.event_type == "response_slow")
    }
    response_buckets = response_events.group_by { |e| (e.video_time / 10).floor * 10 }

    @video_operations_map_data = operation_buckets.map do |time, events|
      pause_count = events.count { |e| e.event_type&.include?("pause") }
      seek_count = events.count { |e| e.event_type&.include?("seek") || e.event_type&.include?("skip") }
      response_count = response_buckets[time]&.count || 0
      minutes = time / 60
      seconds = (time % 60).to_s.rjust(2, "0")
      {
        time: time,
        label: "#{minutes}:#{seconds}",
        pause: pause_count,
        seek: seek_count,
        response: response_count,
        total: events.count + response_count
      }
    end

    # 操作がない時間帯でも回答がある場合は追加
    response_buckets.each do |time, events|
      unless @video_operations_map_data.any? { |d| d[:time] == time }
        minutes = time / 60
        seconds = (time % 60).to_s.rjust(2, "0")
        @video_operations_map_data << {
          time: time,
          label: "#{minutes}:#{seconds}",
          pause: 0,
          seek: 0,
          response: events.count,
          total: events.count
        }
      end
    end

    @video_operations_map_data.sort_by! { |d| d[:time] }

    # ユーザー別の動画操作マップ
    @user_operations_map_data = @learning_sessions.where(video_id: @video.id).map do |session|
      # メモリ上でフィルタリング（event_categoryはメソッドなのでSQLでは使えない）
      user_ops = session.timestamp_events
                        .where.not(video_time: nil)
                        .where("video_time > 0")
                        .where("event_type LIKE ? OR event_type LIKE ? OR event_type LIKE ?",
                               "%pause%", "%seek%", "%skip%")
                        .select { |e| e.event_type&.match?(/video/i) }

      next nil if user_ops.empty?

      ops_by_time = user_ops.group_by { |e| (e.video_time / 10).floor * 10 }
      {
        label: "#{session.user.email.split('@').first} (#{session.session_start_time.strftime('%m/%d %H:%M')} ID:#{session.id})",
        session_id: session.id,
        data: ops_by_time.map do |time, events|
          {
            x: time,
            y: events.count,
            pause: events.count { |e| e.event_type&.include?("pause") },
            seek: events.count { |e| e.event_type&.include?("seek") || e.event_type&.include?("skip") }
          }
        end.sort_by { |d| d[:x] }
      }
    end.compact

    # 7. 回答データ（分類分析用）
    # 方針：UserResponseテーブル（実際の回答データ）を第一優先で使用する
    # 各回答に関連するセッションを見つけるために、created_atの時間帯でマッチさせる

    Rails.logger.info "[回答データ] ビデオ #{@video.id} のUserResponse総数: #{@video.user_responses.count}"

    all_user_responses = @video.user_responses.includes(:user, :question).to_a
    Rails.logger.info "[回答データ] 取得したUserResponse数: #{all_user_responses.count}"

    # セッション情報をハッシュで事前構築（マッチング高速化）
    sessions_by_user = @learning_sessions.group_by(&:user_id)

    @response_data = all_user_responses.map { |response|
      # 回答の作成時刻に基づいて、対応するセッションを探す
      # 同じユーザーのセッションから探す（最初に日付でフィルタ）
      user_sessions = sessions_by_user[response.user_id] || []

      Rails.logger.debug "[回答データ] 回答 #{response.id}: ユーザー=#{response.user_id}, 時刻=#{response.created_at}, ユーザーのセッション数=#{user_sessions.count}"

      matching_session = user_sessions.find { |s|
        response_time = response.created_at
        session_start = s.session_start_time
        # セッション終了時刻がなければ、セッション開始から24時間後と仮定（長めに）
        session_end = s.session_end_time || s.session_start_time + 24.hours

        # 回答がセッション時間帯内に作成されたかチェック
        in_range = response_time >= session_start && response_time <= session_end
        Rails.logger.debug "[回答データ] セッション #{s.id}: 開始=#{session_start}, 終了=#{session_end}, 回答時刻=#{response_time}, マッチ=#{in_range}" if user_sessions.count <= 3
        in_range
      }

      unless matching_session
        Rails.logger.warn "[回答データ] ⚠️ 回答 #{response.id}（ユーザー=#{response.user_id}, 時刻=#{response.created_at}）のセッションが見つかりません"
        # セッションが見つからない場合、ユーザーの最新セッションを使用（フォールバック）
        if user_sessions.any?
          matching_session = user_sessions.max_by { |s| s.session_start_time }
          Rails.logger.info "[回答データ] フォールバック: 最新セッション #{matching_session.id} を使用"
        else
          next
        end
      end

      {
        session_id: matching_session.id,
        question_id: response.question_id,
        correct: response.is_correct?,
        response_time: response.response_time,
        user_id: response.user_id,
        user_email: response.user&.email
      }
    }.compact

    Rails.logger.info "[回答データ] 最終的な回答データ数: #{@response_data.count}"

    # 重複チェック
    session_response_counts = @response_data.group_by { |r| r[:session_id] }.map { |sid, ary| [ sid, ary.count ] }
    Rails.logger.info "[回答データ] セッション別回答数: #{session_response_counts.inspect}"
  end

  # CSV Export Methods
  def export_summary
    require "csv"

    # 統計データを計算（analyticsアクションと同じロジック）
    questions = @video.questions.includes(:user_responses, :options).order(:time_position)
    user_responses = @video.user_responses.includes(:user, :question).order(:created_at)
    learning_sessions = @video.learning_sessions.includes(:user, :timestamp_events).order(:session_start_time)

    total_responses = user_responses.count
    unique_users = user_responses.joins(:user).distinct.count(:user_id)
    correct_responses = user_responses.where(is_correct: true).count
    accuracy_rate = total_responses > 0 ? (correct_responses.to_f / total_responses * 100).round(1) : 0

    total_sessions = learning_sessions.count
    completed_sessions = learning_sessions.where.not(session_end_time: nil).count

    completed = learning_sessions.where.not(session_end_time: nil)
    if completed.any?
      durations = completed.map { |s| (s.session_end_time - s.session_start_time).to_i }
      average_duration = (durations.sum.to_f / durations.length / 60).round(1)
    else
      average_duration = 0
    end

    average_score = learning_sessions.where.not(final_score: nil).average(:final_score)&.round(1) || 0

    # 動画操作統計
    valid_sessions = learning_sessions.where.not(session_end_time: nil).select { |s| s.duration >= 60 }
    if valid_sessions.any?
      total_pause = valid_sessions.sum { |s| s.video_operation_stats[:pause_count] }
      total_forward = valid_sessions.sum { |s| s.video_operation_stats[:forward_seek_count] }
      total_backward = valid_sessions.sum { |s| s.video_operation_stats[:backward_seek_count] }
      total_rate = valid_sessions.sum { |s| s.video_operation_stats[:playback_rate_change_count] }

      avg_pause = (total_pause.to_f / valid_sessions.count).round(1)
      avg_forward = (total_forward.to_f / valid_sessions.count).round(1)
      avg_backward = (total_backward.to_f / valid_sessions.count).round(1)
      avg_rate = (total_rate.to_f / valid_sessions.count).round(1)
    else
      avg_pause = avg_forward = avg_backward = avg_rate = 0
    end

    csv_data = "\uFEFF" + CSV.generate(headers: true, encoding: "UTF-8") do |csv|
      csv << [ "項目", "値" ]
      csv << [ "動画タイトル", @video.title ]
      csv << [ "分析日時", Time.current.strftime("%Y-%m-%d %H:%M:%S") ]
      csv << []
      csv << [ "基本統計" ]
      csv << [ "総学習セッション数", total_sessions ]
      csv << [ "完了セッション数", completed_sessions ]
      csv << [ "ユニークユーザー数", unique_users ]
      csv << [ "平均セッション時間(分)", average_duration ]
      csv << [ "平均最終スコア", average_score ]
      csv << []
      csv << [ "問題統計" ]
      csv << [ "総問題数", questions.count ]
      csv << [ "総回答数", total_responses ]
      csv << [ "正解数", correct_responses ]
      csv << [ "正解率(%)", accuracy_rate ]
      csv << []
      csv << [ "動画操作統計(1分以上のセッション)" ]
      csv << [ "平均一時停止回数", avg_pause ]
      csv << [ "平均早送り回数", avg_forward ]
      csv << [ "平均巻き戻し回数", avg_backward ]
      csv << [ "平均再生速度変更回数", avg_rate ]
    end

    send_data csv_data, filename: "analytics_summary_#{@video.id}_#{Time.current.strftime('%Y%m%d')}.csv", type: "text/csv; charset=utf-8"
  end

  def export_sessions
    require "csv"

    learning_sessions = @video.learning_sessions.includes(:user, :timestamp_events).order(:session_start_time)

    csv_data = "\uFEFF" + CSV.generate(headers: true, encoding: "UTF-8") do |csv|
      csv << [
        "セッションID", "ユーザー名", "ユーザーID", "開始日時", "終了日時",
        "セッション時間(秒)", "セッション時間(分)", "初期スコア", "最終スコア", "スコア変動",
        "一時停止回数", "早送り回数", "巻き戻し回数", "再生速度変更回数",
        "顔未検出回数", "目線停止回数", "集中注視回数", "問題確認回数",
        "素早い回答回数", "回答遅延回数", "メモ入力回数",
        "問題表示回数", "正解回答数", "誤答回数"
      ]

      learning_sessions.each do |session|
        events = session.timestamp_events
        ops = session.video_operation_stats

        initial_score = 20
        final_score = session.final_score || 0
        score_change = final_score - initial_score

        face_not_detected = events.where("event_type LIKE '%face_not_detected%' OR description LIKE '%顔未検出%'").count
        movement_stop = events.where("event_type LIKE '%movement_stop%' OR description LIKE '%目線停止%'").count
        center_gaze = events.where("event_type LIKE '%center_gaze%' OR description LIKE '%集中注視%'").count
        question_confirm = events.where("event_type LIKE '%question_confirm%' OR description LIKE '%問題確認%'").count
        quick_response = events.where("event_type LIKE '%quick_response%' OR description LIKE '%素早い回答%'").count
        response_delay = events.where("event_type LIKE '%response_delay%' OR description LIKE '%回答遅延%'").count
        note_input = events.where("event_type LIKE '%note%' OR description LIKE '%メモ%'").count
        question_display = events.where(event_type: "question_display").count

        # 問題回答統計
        question_ids = @video.questions.pluck(:id)
        user_responses = UserResponse.where(user: session.user, question_id: question_ids)
        correct_count = user_responses.where(is_correct: true).count
        incorrect_count = user_responses.where(is_correct: false).count

        csv << [
          session.id,
          session.user.email,
          session.user.id,
          session.session_start_time.strftime("%Y-%m-%d %H:%M:%S"),
          session.session_end_time&.strftime("%Y-%m-%d %H:%M:%S") || "進行中",
          session.duration,
          session.duration_in_minutes.round(1),
          initial_score,
          final_score,
          score_change > 0 ? "+#{score_change}" : score_change,
          ops[:pause_count],
          ops[:forward_seek_count],
          ops[:backward_seek_count],
          ops[:playback_rate_change_count],
          face_not_detected,
          movement_stop,
          center_gaze,
          question_confirm,
          quick_response,
          response_delay,
          note_input,
          question_display,
          correct_count,
          incorrect_count
        ]
      end
    end

    send_data csv_data, filename: "sessions_detail_#{@video.id}_#{Time.current.strftime('%Y%m%d')}.csv", type: "text/csv; charset=utf-8"
  end

  def export_classification
    require "csv"

    desc_order = params[:email_order] == "desc"

    sessions_loaded = @video.learning_sessions
                            .includes(:user)
                            .to_a
                            .select { |s| s.user.present? }
                            .sort_by { |s| s.user.email.to_s.downcase }
    sessions_loaded.reverse! if desc_order

    questions = @video.questions.order(:time_position).to_a

    question_ids = questions.map(&:id)
    user_ids     = sessions_loaded.map(&:user_id).uniq

    # ユーザー×問題ごとの最新回答をまとめて取得（時間フィルターなし）
    # UserResponse に learning_session_id がないため時間範囲での絞り込みは行わず、
    # ユーザーがその動画の問題に回答したかどうかだけを見る
    responses_by_user_q =
      if question_ids.any? && user_ids.any?
        raw = UserResponse
                .where(user_id: user_ids, question_id: question_ids)
                .select(:user_id, :question_id, :is_correct, :created_at)
                .order(:created_at)
                .to_a
        # 同じユーザー×問題が複数あれば最新を優先
        result = Hash.new { |h, k| h[k] = {} }
        raw.each { |r| result[r.user_id][r.question_id] = r }
        result
      else
        Hash.new { |h, k| h[k] = {} }
      end

    q_headers = questions.each_with_index.map { |q, i| "Q#{i + 1}: #{(q.content || '').truncate(30)}" }

    csv_data = "﻿" + CSV.generate(headers: true, encoding: "UTF-8") do |csv|
      csv << [ "メールアドレス", "グループ", "開始時刻", "終了時刻", "学習時間(分)", "セッション経過時間(分)", *q_headers ]

      sessions_loaded.each do |session|
        user_responses = responses_by_user_q[session.user_id]

        q_results = questions.map do |q|
          r = user_responses[q.id]
          if r.nil?          then "未回答"
          elsif r.is_correct then "○"
          else                    "×"
          end
        end

        csv << [
          session.user.email,
          session.session_group_label,
          session.session_start_time&.strftime("%Y-%m-%d %H:%M:%S") || "",
          session.session_end_time&.strftime("%Y-%m-%d %H:%M:%S") || "進行中",
          session.duration_in_minutes.round(1),
          (session.last_session_elapsed.to_f / 60.0).round(1),
          *q_results
        ]
      end
    end

    send_data csv_data,
              filename: "classification_#{@video.id}_#{Time.current.strftime('%Y%m%d')}.csv",
              type: "text/csv; charset=utf-8"
  end

  def export_events
    require "csv"

    # timestamp_events は下でセッションごとに読み直すので先読みしない（全イベントを二重に持たないため）
    learning_sessions = @video.learning_sessions.includes(:user).order(:session_start_time)

    csv_data = "\uFEFF" + CSV.generate(headers: true, encoding: "UTF-8") do |csv|
      csv << [
        "セッションID", "ユーザー名", "イベント番号", "タイムスタンプ",
        "セッション経過時間(秒)", "動画再生時間(秒)", "イベントタイプ", "説明",
        "スコア変動", "累積スコア", "追加データ", "「？」の前後で集中度から除外"
      ]

      learning_sessions.each do |session|
        events = session.timestamp_events.order(:timestamp)
        confusion_intervals = ConfusionExclusion.intervals(events)
        cumulative_score = 20

        events.each_with_index do |event, index|
          # スコア変動を計算
          score_change = 0
          if event.additional_data.is_a?(Hash) && event.additional_data["scoreChange"]
            score_change = event.additional_data["scoreChange"]
            cumulative_score += score_change
          elsif event.additional_data.is_a?(String)
            begin
              data = JSON.parse(event.additional_data)
              if data["scoreChange"]
                score_change = data["scoreChange"]
                cumulative_score += score_change
              end
            rescue JSON::ParserError
              # JSONパースエラーは無視
            end
          end

          additional_data_str = event.additional_data.is_a?(Hash) ? event.additional_data.to_json : event.additional_data.to_s

          csv << [
            session.id,
            session.user.email,
            index + 1,
            event.timestamp.strftime("%Y-%m-%d %H:%M:%S.%L"),
            event.session_elapsed&.round(1) || 0,
            event.video_time&.round(1) || 0,
            event.event_type,
            event.description,
            score_change != 0 ? (score_change > 0 ? "+#{score_change}" : score_change) : "",
            cumulative_score,
            additional_data_str,
            ConfusionExclusion.excluded_score_event?(event, confusion_intervals) ? "除外" : ""
          ]
        end
      end
    end

    send_data csv_data, filename: "events_timeline_#{@video.id}_#{Time.current.strftime('%Y%m%d')}.csv", type: "text/csv; charset=utf-8"
  end

  def export_pauses
    require "csv"

    learning_sessions = @video.learning_sessions.includes(:user, :timestamp_events).order(:session_start_time)

    csv_data = "﻿" + CSV.generate(headers: true, encoding: "UTF-8") do |csv|
      csv << [
        "セッションID", "ユーザー名", "セッション開始日時",
        "動画位置(秒)", "動画位置(mm:ss)",
        "停止時間(秒)", "停止カテゴリ",
        "停止開始_セッション経過(秒)", "再生再開_セッション経過(秒)"
      ]

      learning_sessions.each do |session|
        pause_play = session.timestamp_events
          .select { |e| e.event_type == "video_pause" || e.event_type == "video_play" }
          .sort_by { |e| e.session_elapsed.to_f }

        last_pause = nil
        pause_play.each do |event|
          if event.event_type == "video_pause"
            last_pause = event
          elsif event.event_type == "video_play" && last_pause
            dur = event.session_elapsed.to_f - last_pause.session_elapsed.to_f
            next if dur < 3 || dur > 600

            vt = last_pause.video_time.to_f
            mm = vt.to_i / 60
            ss = (vt.to_i % 60).to_s.rjust(2, "0")
            category = case dur
            when 3...15   then "短い停止(3-15秒)"
            when 15...30  then "書き取り開始(15-30秒)"
            when 30...60  then "書き取り中(30-60秒)"
            when 60...120 then "長い書き取り(1-2分)"
            when 120...300 then "非常に長い停止(2-5分)"
            else               "超長停止(5-10分)"
            end

            csv << [
              session.id,
              session.user.email,
              session.session_start_time.strftime("%Y-%m-%d %H:%M:%S"),
              vt.round(1),
              "#{mm}:#{ss}",
              dur.round(1),
              category,
              last_pause.session_elapsed.to_f.round(1),
              event.session_elapsed.to_f.round(1)
            ]
            last_pause = nil
          end
        end
      end
    end

    send_data csv_data, filename: "pause_analysis_#{@video.id}_#{Time.current.strftime('%Y%m%d')}.csv", type: "text/csv; charset=utf-8"
  end

  # 問題表示時の巻き戻し: 1行 = 1回の問題表示（巻き戻さなかった表示も出すので、巻き戻しの有無で比較できる）
  def export_question_rewinds
    require "csv"

    rows = question_rewind_rows

    csv_data = "\uFEFF" + CSV.generate(headers: true, encoding: "UTF-8") do |csv|
      csv << [
        "セッションID", "ユーザー名", "問題ID", "問題の表示位置(秒)",
        "問題が出た_セッション経過(秒)", "問題文を表示_セッション経過(秒)", "回答送信_セッション経過(秒)", "回答した",
        "問題表示中の巻き戻し回数", "巻き戻した合計(秒)", "最も前に戻った位置(秒)", "最初の巻き戻しまで(秒)",
        "表示ボタン前の巻き戻し回数", "回答後#{QuestionRewindDetector::AFTER_ANSWER_WINDOW.to_i}秒以内の巻き戻し回数",
        "正誤", "巻き戻しの内訳(from→to)"
      ]

      rows.each do |r|
        csv << [
          r[:session_id],
          r[:user_email],
          r[:question_id] || "不明",
          r[:question_time],
          r[:shown_at]&.round(1),
          r[:revealed_at]&.round(1),
          r[:answered_at]&.round(1),
          r[:answered] ? "はい" : "いいえ",
          r[:during_count],
          r[:during_total_sec],
          r[:during_earliest_to],
          r[:first_rewind_delay],
          r[:before_reveal_count],
          r[:after_count],
          r[:is_correct].nil? ? "" : (r[:is_correct] ? "正解" : "不正解"),
          r[:rewinds].map { |rw| "#{rw[:from]}→#{rw[:to]}" }.join(" / ")
        ]
      end
    end

    send_data csv_data, filename: "question_rewinds_#{@video.id}_#{Time.current.strftime('%Y%m%d')}.csv", type: "text/csv; charset=utf-8"
  end

  def export_questions
    require "csv"

    questions = @video.questions.includes(:user_responses).order(:time_position)

    csv_data = "\uFEFF" + CSV.generate(headers: true, encoding: "UTF-8") do |csv|
      csv << [
        "問題ID", "問題内容", "表示位置(秒)", "総回答数", "正解数", "誤答数", "正解率(%)",
        "平均回答時間(秒)", "平均反応時間(秒)", "反応時間の記録数"
      ]

      questions.each do |question|
        responses = question.user_responses
        total_count = responses.count
        correct_count = responses.where(is_correct: true).count
        incorrect_count = responses.where(is_correct: false).count
        accuracy = total_count > 0 ? (correct_count.to_f / total_count * 100).round(1) : 0
        avg_time     = responses.average(:response_time)
        avg_reaction = responses.average(:reaction_time)

        csv << [
          question.id,
          question.content.gsub(/\r?\n/, " ").truncate(100),
          question.time_position,
          total_count,
          correct_count,
          incorrect_count,
          accuracy,
          avg_time ? (avg_time / 1000.0).round(2) : "",
          avg_reaction ? (avg_reaction / 1000.0).round(2) : "",
          responses.where.not(reaction_time: nil).count
        ]
      end
    end

    send_data csv_data, filename: "questions_stats_#{@video.id}_#{Time.current.strftime('%Y%m%d')}.csv", type: "text/csv; charset=utf-8"
  end

  # ============================================================
  # K-meansクラスタリング
  # ============================================================
  def session_metrics
    sessions = @video.learning_sessions
                     .where("last_session_elapsed > 0")
                     .includes(:timestamp_events)
    video_length = resolve_video_length(sessions)
    features     = compute_session_features(sessions, video_length)
    render json: {
      ok: true,
      session_metrics: features.map { |f|
        { session_id: f[:session_id], current_group: f[:current_group], **f[:raw] }
      }
    }
  end

  def cluster_sessions
    k = (params[:k] || 6).to_i.clamp(2, 8)

    sessions = @video.learning_sessions
                     .where("last_session_elapsed > 0")
                     .includes(:timestamp_events)

    return render json: { ok: false, error: "セッションが不足しています" } if sessions.size < 2

    video_length     = resolve_video_length(sessions)
    session_features = compute_session_features(sessions, video_length)

    feature_keys = %i[effective_speed skip_coverage duration_ratio skip_rate playing_speed]
    raw_matrix   = session_features.map { |sf| feature_keys.map { |k| sf[:raw][k] } }

    # min-max 正規化
    mins = feature_keys.size.times.map { |d| raw_matrix.map { |r| r[d] }.min }
    maxs = feature_keys.size.times.map { |d| raw_matrix.map { |r| r[d] }.max }
    norm_matrix = raw_matrix.map { |row|
      row.each_with_index.map { |v, d|
        range = maxs[d] - mins[d]; range > 0 ? (v - mins[d]) / range : 0.0
      }
    }

    result    = kmeans_cluster(norm_matrix, [ k, session_features.size ].min)
    n_cluster = result[:centroids].size

    clusters = n_cluster.times.map do |ci|
      idxs  = result[:assignments].each_index.select { |i| result[:assignments][i] == ci }
      sfs   = idxs.map { |i| session_features[i] }
      cent  = result[:centroids][ci]

      # 重心を逆正規化して人間が読める値に
      cent_display = feature_keys.each_with_index.map { |fk, d|
        range = maxs[d] - mins[d]
        v = range > 0 ? cent[d] * range + mins[d] : mins[d]
        [ fk, v.round(3) ]
      }.to_h

      { cluster_id:      ci,
        session_ids:     sfs.map { |s| s[:session_id] },
        count:           sfs.size,
        centroid:        cent_display,
        suggested_group: suggest_group_from_centroid(cent_display) }
    end.sort_by { |c| -c[:count] }

    render json: {
      ok:               true,
      clusters:         clusters,
      session_assignments: session_features.map.with_index { |sf, i|
        { session_id: sf[:session_id], cluster_id: result[:assignments][i],
          current_group: sf[:current_group] }
      },
      video_length: video_length.round(1)
    }
  end

  def reset_all_groups
    @video.learning_sessions.update_all(session_group: nil)
    render json: { ok: true }
  end

  def bulk_update_groups
    assignments = params[:assignments]
    return render json: { ok: false, error: "データなし" }, status: :bad_request unless assignments

    allowed = LearningSession::SESSION_GROUPS.keys + [ nil, "" ]
    updated = 0
    assignments.each do |session_id, group|
      group = group.presence
      next unless allowed.include?(group)
      session = @video.learning_sessions.find_by(id: session_id.to_i)
      next unless session
      session.update!(session_group: group)
      updated += 1
    end
    render json: { ok: true, updated: updated }
  end

  def update_session_group
    @session = @video.learning_sessions.find(params[:session_id])
    group = params[:session_group].presence
    allowed = LearningSession::SESSION_GROUPS.keys + [ nil ]
    unless allowed.include?(group)
      render json: { ok: false, error: "不正なグループ値です" }, status: :unprocessable_entity
      return
    end
    @session.update!(session_group: group)
    render json: { ok: true, label: @session.session_group_label }
  rescue ActiveRecord::RecordNotFound
    render json: { ok: false, error: "セッションが見つかりません" }, status: :not_found
  end

  def destroy_session
    @session = LearningSession.find(params[:session_id])

    if @session && @session.video_id == @video.id
      @session.destroy
      respond_to do |format|
        format.json { render json: { success: true } }
        format.html { redirect_to video_management_analytics_path(video_id: @video), notice: "学習セッションを削除しました。" }
      end
    else
      respond_to do |format|
        format.json { render json: { success: false, error: "セッションの削除に失敗しました。" }, status: :unprocessable_entity }
        format.html { redirect_to video_management_analytics_path(video_id: @video), alert: "セッションの削除に失敗しました。" }
      end
    end
  end

  def delete_sessions
    # リクエストボディからセッションIDを取得
    session_ids = params[:session_ids]

    if session_ids.blank?
      render json: { success: false, error: "セッションIDが指定されていません" }, status: :bad_request
      return
    end

    # セッションを取得（すべてのセッションに対して権限チェック）
    sessions = LearningSession.where(id: session_ids)

    # 権限チェック：すべてのセッションが管理可能な動画に属しているか
    unauthorized_sessions = sessions.reject do |session|
      video = session.video
      current_user.can_manage_video?(video)
    end

    if unauthorized_sessions.any?
      render json: { success: false, error: "一部のセッションに対する管理権限がありません" }, status: :forbidden
      return
    end

    # トランザクションで削除実行
    deleted_count = 0
    deleted_responses_count = 0

    ActiveRecord::Base.transaction do
      sessions.each do |session|
        # 関連する回答を削除
        responses = session.associated_user_responses
        deleted_responses_count += responses.destroy_all.count
      end

      # セッション自体を削除（timestamp_eventsも自動削除される）
      deleted_count = sessions.destroy_all.count
    end

    render json: {
      success: true,
      deleted_count: deleted_count,
      deleted_responses_count: deleted_responses_count
    }
  rescue => e
    Rails.logger.error "セッション削除エラー: #{e.message}"
    render json: { success: false, error: e.message }, status: :internal_server_error
  end

  def delete_response
    response_id = params[:response_id]

    if response_id.blank?
      render json: { success: false, error: "回答IDが指定されていません" }, status: :bad_request
      return
    end

    # 回答を取得
    user_response = UserResponse.find_by(id: response_id)

    unless user_response
      render json: { success: false, error: "回答が見つかりません" }, status: :not_found
      return
    end

    # 権限チェック：この回答が属する問題の動画を管理できるか
    video = user_response.question.video
    unless current_user.can_manage_video?(video)
      render json: { success: false, error: "管理権限がありません" }, status: :forbidden
      return
    end

    # 削除実行
    user_response.destroy

    render json: { success: true }
  rescue => e
    Rails.logger.error "回答削除エラー: #{e.message}"
    render json: { success: false, error: e.message }, status: :internal_server_error
  end

  def delete_responses
    response_ids = params[:response_ids]

    if response_ids.blank?
      render json: { success: false, error: "回答IDが指定されていません" }, status: :bad_request
      return
    end

    # 回答を取得
    user_responses = UserResponse.where(id: response_ids)

    # 権限チェック：すべての回答が管理可能な動画に属しているか
    unauthorized_responses = user_responses.reject do |response|
      video = response.question.video
      current_user.can_manage_video?(video)
    end

    if unauthorized_responses.any?
      render json: { success: false, error: "一部の回答に対する管理権限がありません" }, status: :forbidden
      return
    end

    # 削除実行
    deleted_count = user_responses.destroy_all.count

    render json: { success: true, deleted_count: deleted_count }
  rescue => e
    Rails.logger.error "回答一括削除エラー: #{e.message}"
    render json: { success: false, error: e.message }, status: :internal_server_error
  end

  def session_events_page
    @session   = @video.learning_sessions.includes(:user).find(params[:session_id])
    allowed_cols = %w[session_elapsed video_time timestamp]
    sort_col  = allowed_cols.include?(params[:sort]) ? params[:sort] : "session_elapsed"
    sort_dir  = params[:dir] == "desc" ? :desc : :asc
    @sort_col  = sort_col
    @sort_dir  = sort_dir
    @events    = @session.timestamp_events.order(sort_col => sort_dir)
    @responses = @session.associated_user_responses.includes(:question).order(:created_at)
    undo = session[:undo_shift]
    @can_undo  = undo.present? &&
                 undo["video_id"].to_i   == @video.id &&
                 undo["session_id"].to_i == @session.id
  end

  def destroy_events
    @session = @video.learning_sessions.find(params[:session_id])
    event_ids = Array(params[:event_ids]).map(&:to_i).select(&:positive?)

    if event_ids.blank?
      redirect_to video_management_session_events_path(video_id: @video, session_id: @session),
        alert: "削除するイベントを選択してください。"
      return
    end

    deleted_count = @session.timestamp_events.where(id: event_ids).destroy_all.count

    redirect_to video_management_session_events_path(video_id: @video, session_id: @session),
      notice: "#{deleted_count}件のイベントを削除しました。"
  end

  def shift_elapsed
    @session  = @video.learning_sessions.find(params[:session_id])
    event_ids = Array(params[:event_ids]).map(&:to_i).select(&:positive?)
    shift     = params[:shift_amount].to_f

    if event_ids.blank?
      redirect_to video_management_session_events_path(video_id: @video, session_id: @session),
        alert: "シフトするイベントを選択してください。"
      return
    end
    if shift.zero? || !shift.finite?
      redirect_to video_management_session_events_path(video_id: @video, session_id: @session),
        alert: "シフト量（0以外の数値）を入力してください。"
      return
    end

    count = @session.timestamp_events.where(id: event_ids)
                    .update_all("session_elapsed = COALESCE(session_elapsed, 0) + #{shift.round(3)}")

    # Undo 用: イベントIDとシフト量だけ保存（Cookie サイズを抑える）
    session[:undo_shift] = {
      "video_id"   => @video.id,
      "session_id" => @session.id,
      "event_ids"  => event_ids,
      "shift"      => shift.round(3)
    }

    sign = shift.positive? ? "+" : ""
    redirect_to video_management_session_events_path(video_id: @video, session_id: @session),
      notice: "#{count}件の経過時間を #{sign}#{shift.round(3)}秒 シフトしました。"
  end

  def undo_shift
    @session = @video.learning_sessions.find(params[:session_id])
    undo = session[:undo_shift]

    unless undo &&
           undo["video_id"].to_i   == @video.id &&
           undo["session_id"].to_i == @session.id
      redirect_to video_management_session_events_path(video_id: @video, session_id: @session),
        alert: "元に戻すデータがありません。"
      return
    end

    reverse = -undo["shift"].to_f
    count = @session.timestamp_events.where(id: undo["event_ids"])
                    .update_all("session_elapsed = COALESCE(session_elapsed, 0) + #{reverse.round(3)}")

    session[:undo_shift] = nil
    sign = reverse.positive? ? "+" : ""
    redirect_to video_management_session_events_path(video_id: @video, session_id: @session),
      notice: "#{count}件の経過時間を #{sign}#{reverse.round(3)}秒 シフトして元に戻しました。"
  end

  # 視聴者のプレイヤーから視線サンプルを受け取る（record_gaze が有効な動画のみ）
  GAZE_BATCH_LIMIT = 2000

  def save_gaze_samples
    return head :forbidden unless @video.record_gaze?

    learning_session = current_user.learning_sessions.find_by(id: params[:session_id], video_id: @video.id)
    return head :not_found unless learning_session

    samples = params[:samples]
    samples = JSON.parse(samples) if samples.is_a?(String)
    samples = Array(samples).first(GAZE_BATCH_LIMIT)
    return render json: { ok: true, saved: 0 } if samples.empty?

    rows = samples.filter_map do |s|
      s = s.respond_to?(:to_unsafe_h) ? s.to_unsafe_h : s
      next unless s["t"].present?
      {
        learning_session_id: learning_session.id,
        recorded_at_ms:      s["t"].to_i,
        session_elapsed:     s["se"]&.to_f,
        video_time:          s["vt"]&.to_f,
        gaze_x:              s["gx"]&.to_f,
        gaze_y:              s["gy"]&.to_f,
        velocity_x:          s["vx"]&.to_f,
        velocity_y:          s["vy"]&.to_f,
        concentration_score: s["cs"]&.to_f,
        face_detected:       ActiveModel::Type::Boolean.new.cast(s["fd"]),
        video_state:         s["vs"].to_s.first(20),
        gaze_region:         GAZE_REGIONS.key?(s["rg"]) ? s["rg"] : nil,
        posture_shift:       s["ps"]&.to_f,
        distance_ratio:      s["dr"]&.to_f,
        head_shift_cm:       s["hs"]&.to_f,
        head_roll_deg:       s["hr"]&.to_f,
        screen_x:            s["sx"]&.to_f,
        screen_y:            s["sy"]&.to_f,
        screen_vx:           s["svx"]&.to_f,
        screen_vy:           s["svy"]&.to_f
      }
    end
    GazeSample.insert_all(rows) if rows.any?

    render json: { ok: true, saved: rows.size }
  rescue JSON::ParserError
    render json: { ok: false, error: "invalid samples" }, status: :unprocessable_entity
  end

  GAZE_CHART_EVENTS = {
    "question_ready"   => "問題出現",
    "question_display" => "問題表示",
    "question_reveal"  => "「問題を表示」押下",
    "answer_submit"    => "回答送信",
    "question_gaze"    => "問題パネルを見た",
    "gaze_recalibration" => "再キャリブレーション",
    "gaze_display_change" => "表示の変化（全画面の解除など）",
    "confusion_mark"   => "「？」ボタン"
  }.freeze

  # セッション別の視線グラフ用データ。
  # 時間軸は recorded_at_ms を使う（session_elapsed はセッション復元時に値が飛ぶことがあるため）
  def session_gaze
    learning_session = @video.learning_sessions.find(params[:session_id])
    rows = learning_session.gaze_samples.order(:recorded_at_ms)
             .pluck(:recorded_at_ms, :session_elapsed, :gaze_x, :gaze_y, :velocity_x, :velocity_y, :video_time, :face_detected, :gaze_region, :posture_shift,
                    :screen_x, :screen_y, :screen_vx, :screen_vy, :concentration_score)
    return render json: { samples: [], events: [], regions: GAZE_REGIONS } if rows.empty?

    start_ms = rows.first[0]
    # キャリブレーション後の値があるサンプルは、位置・速度のグラフにそちらを使う（calibrated = 1）
    samples = rows.map do |t, _se, gx, gy, vx, vy, vt, face, rg, ps, sx, sy, svx, svy, cs|
      calibrated = !sx.nil?
      [ ((t - start_ms) / 1000.0).round(3),
        calibrated ? sx : gx, calibrated ? sy : gy, calibrated ? svx : vx, calibrated ? svy : vy,
        vt, face ? 1 : 0, rg, ps&.round(2), calibrated ? 1 : 0, cs&.round(1) ]
    end

    events = learning_session.timestamp_events.where(event_type: GAZE_CHART_EVENTS.keys).order(:timestamp).to_a
    # ボタン方式では question_display が押下と同時に記録されるので、線が重ならないよう除く
    events.reject! { |e| e.event_type == "question_display" } if events.any? { |e| e.event_type == "question_ready" }

    event_rows = events.map do |e|
      { t: ((gaze_time_of_event(e, rows) - start_ms) / 1000.0).round(3),
        type: e.event_type,
        label: GAZE_CHART_EVENTS[e.event_type] }
    end

    render json: { samples: samples, events: event_rows, regions: GAZE_REGIONS }
  end

  GAZE_REGIONS = {
    "center"       => "画面中央",
    "top_left"     => "左上",
    "top_right"    => "右上",
    "bottom_left"  => "左下",
    "bottom_right" => "右下",
    "off_top"      => "画面外（上）",
    "off_bottom"   => "画面外（下）",
    "off_left"     => "画面外（左）",
    "off_right"    => "画面外（右）",
    "no_face"      => "顔未検出"
  }.freeze

  # 視線サンプルの CSV 出力（session_id 指定時はそのセッションのみ）
  def export_gaze_samples
    require "csv"

    sessions = @video.learning_sessions.includes(:user).order(:id)
    sessions = sessions.where(id: params[:session_id]) if params[:session_id].present?

    csv_data = CSV.generate(headers: true) do |csv|
      csv << %w[session_id user_email recorded_at_ms recorded_at session_elapsed video_time
                gaze_x gaze_y velocity_x velocity_y concentration_score face_detected video_state
                gaze_region gaze_region_label posture_shift distance_ratio head_shift_cm head_roll_deg
                screen_x screen_y screen_vx screen_vy]
      sessions.each do |ls|
        email = ls.user&.email
        ls.gaze_samples.order(:recorded_at_ms)
          .pluck(:recorded_at_ms, :session_elapsed, :video_time, :gaze_x, :gaze_y,
                 :velocity_x, :velocity_y, :concentration_score, :face_detected, :video_state, :gaze_region,
                 :posture_shift, :distance_ratio, :head_shift_cm, :head_roll_deg,
                 :screen_x, :screen_y, :screen_vx, :screen_vy)
          .each do |t, se, vt, gx, gy, vx, vy, cs, fd, vs, rg, ps, dr, hs, hr, sx, sy, svx, svy|
            csv << [ ls.id, email, t, Time.at(t / 1000.0).in_time_zone.iso8601(3),
                     se, vt, gx, gy, vx, vy, cs, fd, vs, rg, GAZE_REGIONS[rg], ps, dr, hs, hr, sx, sy, svx, svy ]
          end
      end
    end

    suffix = params[:session_id].present? ? "session_#{params[:session_id]}" : "video_#{@video.id}"
    send_data "﻿" + csv_data, filename: "gaze_#{suffix}_#{Time.current.strftime('%Y%m%d')}.csv", type: "text/csv; charset=utf-8"
  end

  private

  def set_video
    @video = Video.find(params[:video_id]) if params[:video_id]
  end

  def check_management_permission
    unless current_user.can_manage_video?(@video)
      redirect_to root_path, alert: "この動画を管理する権限がありません。"
    end
  end

  # 問題表示時の巻き戻しを全セッション分まとめて判定し、受講者名と正誤を付ける（読み取りのみ）
  def question_rewind_rows
    questions = @video.questions.order(:time_position).map { |q| { id: q.id, time_position: q.time_position.to_f } }
    return [] if questions.empty?

    sessions = @video.learning_sessions.includes(:user).order(:session_start_time).to_a
    events_by_session = TimestampEvent
      .where(learning_session_id: sessions.map(&:id), event_type: QuestionRewindDetector::RELEVANT_TYPES)
      .select(:id, :learning_session_id, :event_type, :session_elapsed, :video_time, :additional_data)
      .group_by(&:learning_session_id)

    # 同じ問題に複数回答していれば最初の回答の正誤を使う
    first_response = {}
    UserResponse.where(question_id: questions.map { |q| q[:id] }).order(:created_at).each do |resp|
      first_response[[ resp.user_id, resp.question_id ]] ||= resp
    end

    sessions.flat_map do |session|
      events = events_by_session[session.id]
      next [] if events.blank?

      user = session.user
      QuestionRewindDetector.detect(events, questions).map do |r|
        resp = r[:question_id] && first_response[[ session.user_id, r[:question_id] ]]
        qt = r[:question_time]
        r.merge(
          session_id: session.id,
          user_id: session.user_id,
          user_email: user&.email,
          user_label: user ? (user.name.presence || user.email) : "不明",
          question_label: qt ? "#{qt.to_i / 60}:#{(qt.to_i % 60).to_s.rjust(2, "0")}" : nil,
          is_correct: resp ? resp.is_correct : nil
        )
      end
    end
  end

  # 集中スコア推移の点の色分け用。gaze_region を3つにまとめる（四隅の領域は「画面の中」）
  GAZE_REGION_GROUPS = {
    "center" => "center",
    "top_left" => "inside", "top_right" => "inside", "bottom_left" => "inside", "bottom_right" => "inside",
    "off_top" => "outside", "off_bottom" => "outside", "off_left" => "outside", "off_right" => "outside",
    "no_face" => "none"
  }.freeze
  GAZE_REGION_WINDOW_SEC = 5.0 # 集中度の点（5秒ごと）と同じく、直前5秒間で最も多かった分類を使う

  # セッションの視線データから「経過時間 → 直前5秒間に見ていた領域の分類」を返す関数を作る。
  # 領域の判定結果がないセッションは nil
  def gaze_region_lookup(session)
    rows = session.gaze_samples.where.not(gaze_region: nil).where.not(session_elapsed: nil)
                  .order(:session_elapsed).pluck(:session_elapsed, :gaze_region)
    return nil if rows.empty?

    times = rows.map(&:first)
    lambda do |elapsed|
      return nil if elapsed.nil?
      from = times.bsearch_index { |t| t >= elapsed - GAZE_REGION_WINDOW_SEC } || times.size
      to = (times.bsearch_index { |t| t > elapsed } || times.size) - 1
      return nil if to < from
      counts = rows[from..to].each_with_object(Hash.new(0)) { |(_, rg), h| h[GAZE_REGION_GROUPS[rg] || "none"] += 1 }
      counts.max_by { |_, n| n }.first
    end
  end

  # timestamp_events.timestamp は以前の行では秒単位に切り捨てて保存されているので、
  # その前後の視線サンプルから session_elapsed が最も近いものの時刻をイベント時刻とする（新しい行はミリ秒まで入っている）
  def gaze_time_of_event(event, rows)
    second_ms = (event.timestamp.to_f * 1000).to_i
    nearby = rows.select { |t, se, *| se && (t - second_ms).abs <= 2000 }
    return second_ms if nearby.empty? || event.session_elapsed.nil?

    nearby.min_by { |_t, se, *| (se - event.session_elapsed).abs }[0]
  end

  # ---- 共通：特徴量計算 ----

  def resolve_video_length(sessions)
    return @video.duration.to_f if @video.duration.present? && @video.duration > 0

    all_vt     = sessions.map { |s| s.last_video_time.to_f }.select { |v| v > 0 }.sort
    vt_estimate = if all_vt.any?
      top_n = [ (all_vt.size * 0.1).ceil, 1 ].max
      all_vt.last(top_n).sum.to_f / top_n
    else
      0.0
    end

    # last_video_time が不正確な場合に備え、スキップイベントの最大位置を下限に使う
    max_event_pos = sessions.flat_map(&:timestamp_events)
                            .select { |e| e.event_type == "video_skip" || e.event_type == "video_seek" }
                            .filter_map { |e|
                              add = e.additional_data
                              add = JSON.parse(add) rescue nil if add.is_a?(String)
                              next unless add.is_a?(Hash)
                              [ add["to"].to_f, add["from"].to_f ].max
                            }.max || 0.0

    [ vt_estimate, max_event_pos, 1.0 ].max
  end

  def compute_session_features(sessions, video_length)
    sessions.filter_map do |session|
      elapsed    = session.last_session_elapsed.to_f
      video_time = session.last_video_time.to_f
      next if elapsed <= 0

      skip_count  = 0
      skip_amount = 0.0
      playing           = false
      seg_start_elapsed = nil
      seg_start_vt      = nil
      total_play_dt     = 0.0
      total_play_dv     = 0.0

      session.timestamp_events.order(:session_elapsed).each do |e|
        et = e.event_type
        el = e.session_elapsed.to_f
        vt = e.video_time.to_f

        if et == "video_skip" || et == "video_seek"
          add = e.additional_data
          add = JSON.parse(add) rescue nil if add.is_a?(String)
          if add.is_a?(Hash)
            from_pos = add["from"].to_f
            to_pos   = add["to"].to_f
            if to_pos > from_pos
              skip_count  += 1
              skip_amount += (to_pos - from_pos)
            end
            if playing && seg_start_elapsed
              dt = el - seg_start_elapsed
              dv = from_pos - seg_start_vt
              if dt > 0.5 && dv >= 0
                total_play_dt += dt
                total_play_dv += dv
              end
              seg_start_elapsed = el
              seg_start_vt      = to_pos
            end
          end
          next
        end

        case et
        when "video_play", "session_start"
          playing           = true
          seg_start_elapsed = el
          seg_start_vt      = vt
        when "video_pause", "session_end"
          if playing && seg_start_elapsed
            dt = el - seg_start_elapsed
            dv = vt - seg_start_vt
            if dt > 0.5 && dv >= 0
              total_play_dt += dt
              total_play_dv += dv
            end
          end
          playing           = false
          seg_start_elapsed = nil
        end
      end

      playing_speed =
        if total_play_dt > 0
          (total_play_dv / total_play_dt).round(3)
        else
          (video_time / elapsed).round(3)
        end

      {
        session_id:    session.id,
        current_group: session.session_group,
        raw: {
          effective_speed:        (video_time / elapsed).round(3),
          skip_coverage:          [ (skip_amount / video_length), 1.0 ].min.round(3),
          duration_ratio:         (elapsed / video_length).round(3),
          skip_rate:              (skip_count / [ elapsed / 60.0, 0.1 ].max).round(3),
          playing_speed:          playing_speed,
          session_elapsed_min:    (elapsed / 60.0).round(2)
        }
      }
    end
  end

  # ---- K-means クラスタリング ----

  # k-means++ 初期化付き k-means
  # points: [[Float]] (正規化済み)
  # 戻り値: { assignments: [Integer], centroids: [[Float]] }
  def kmeans_cluster(points, k, max_iterations: 60)
    n    = points.size
    dims = points[0].size
    return { assignments: Array.new(n, 0), centroids: [ points[0].dup ] } if n <= 1

    srand(42) # 再現性のために固定シード

    # k-means++ 初期化
    centroids = [ points.sample.dup ]
    (k - 1).times do
      dists = points.map { |p| centroids.map { |c| euclidean_sq(p, c) }.min }
      total = dists.sum
      break if total == 0
      r = rand * total
      cumsum = 0
      chosen = dists.each_with_index.find { |d, _| (cumsum += d) >= r }&.last || 0
      centroids << points[chosen].dup
    end

    assignments = Array.new(n, 0)
    max_iterations.times do
      new_assignments = points.map { |p|
        centroids.each_with_index.min_by { |c, _| euclidean_sq(p, c) }&.last || 0
      }
      break if new_assignments == assignments
      assignments = new_assignments

      k.times do |ki|
        pts = assignments.each_with_index.filter_map { |a, i| points[i] if a == ki }
        next if pts.empty?
        centroids[ki] = dims.times.map { |d| pts.sum { |p| p[d] } / pts.size.to_f }
      end
    end

    { assignments: assignments, centroids: centroids }
  end

  def euclidean_sq(a, b)
    a.zip(b).sum { |x, y| (x - y)**2 }
  end

  # 重心の特徴量からグループ名を自動推定
  def suggest_group_from_centroid(c)
    speed     = c[:effective_speed]
    skip_cov  = c[:skip_coverage]
    skip_r    = c[:skip_rate].to_f
    dur_ratio = c[:duration_ratio]

    return "too_short"     if dur_ratio < 0.15
    return "too_long"      if dur_ratio > 3.0
    return "fast_and_skip" if speed > 1.3 && (skip_cov > 0.12 || skip_r > 2.0)
    return "fast_speed"    if speed > 1.3
    return "skip_heavy"    if skip_cov > 0.12 || skip_r > 2.0
    "normal"
  end
end
