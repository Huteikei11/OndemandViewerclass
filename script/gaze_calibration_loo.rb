# 視線キャリブレーションの特徴量の組み合わせを、記録済みのキャリブレーションで比較する。
# 9点のうち1点を抜き、残りの点で式を作って抜いた点を予測したときの誤差（Leave-One-Out）を出す。
# 計算は app/views/videos/player.html.erb の buildModel / fitAxis と同じ（標準化 + リッジ回帰）。
#
#   bin/rails runner script/gaze_calibration_loo.rb            # 直近5回分
#   LIMIT=20 bin/rails runner script/gaze_calibration_loo.rb   # 直近20回分
#
# 誤差は画面中央から端までを 1 とした距離（0.35 で「画面中央」の範囲の半径に相当）。
# 新しい組み合わせを試すときは SETS に追加する。

SETS = {
  "現行 左右[eh yaw] / 上下[ev open pitch eh]" => [ %w[eh yaw], %w[ev open pitch eh] ],
  "旧 共通[eh ev yaw pitch]"                   => [ %w[eh ev yaw pitch], %w[eh ev yaw pitch] ],
  "共通[eh ev yaw pitch open]"                 => [ %w[eh ev yaw pitch open], %w[eh ev yaw pitch open] ],
  "左右[eh yaw] / 上下[ev open eh]"             => [ %w[eh yaw], %w[ev open eh] ]
}.freeze
RIDGES = [ 1.0, 0.5 ].freeze

def solve_linear(a, b)
  n = b.size
  m = a.map.with_index { |row, i| row + [ b[i] ] }
  n.times do |c|
    p = (c...n).max_by { |r| m[r][c].abs }
    m[c], m[p] = m[p], m[c]
    return nil if m[c][c].abs < 1e-12
    n.times do |r|
      next if r == c
      k = m[r][c] / m[c][c]
      (c..n).each { |k2| m[r][k2] -= k * m[c][k2] }
    end
  end
  m.map.with_index { |row, i| row[n] / row[i] }
end

# 切片以外にリッジ正則化をかけた最小二乗
def fit_axis(rows, targets, ridge)
  n = rows[0].size + 1
  a = Array.new(n) { |r| Array.new(n) { |c| (r == c && r < n - 1) ? ridge : 0.0 } }
  b = Array.new(n, 0.0)
  rows.each_with_index do |row, i|
    x = row + [ 1 ]
    n.times do |r|
      n.times { |c| a[r][c] += x[r] * x[c] }
      b[r] += x[r] * targets[i]
    end
  end
  solve_linear(a, b)
end

def loo_error(points, keys, axis, ridge)
  errors = points.each_index.map do |i|
    train = points.reject.with_index { |_, j| j == i }
    mean = keys.to_h { |k| v = train.map { |p| p["f"][k] }; [ k, v.sum / v.size ] }
    std = keys.to_h do |k|
      v = train.map { |p| p["f"][k] }
      sd = Math.sqrt(v.sum { |x| (x - mean[k])**2 } / v.size)
      [ k, sd > 1e-6 ? sd : 1 ]
    end
    z = ->(f) { keys.map { |k| (f[k] - mean[k]) / std[k] } }
    w = fit_axis(train.map { |p| z.(p["f"]) }, train.map { |p| p[axis] }, ridge)
    x = z.(points[i]["f"]) + [ 1 ]
    (x.each_with_index.sum { |v, k| v * w[k] } - points[i][axis]).abs
  end
  errors.sum / errors.size
end

limit = (ENV["LIMIT"] || 5).to_i
calibrations = TimestampEvent.where(event_type: "gaze_calibration").order(id: :desc).limit(limit * 3)
                             .map { |e| [ e, JSON.parse(e.additional_data)["calibration"] ] }
                             .uniq { |_, c| c["time"] } # 同じ記録が複数セッションに保存されることがある
                             .first(limit)
abort "gaze_calibration イベントがありません" if calibrations.empty?

calibrations.each do |event, cal|
  points = cal["points"]
  v = cal.dig("model", "validation") || {}
  puts "== event #{event.id} session=#{event.learning_session_id} #{event.timestamp} " \
       "model v#{cal.dig('model', 'version')} 確認 #{v['hits']}/#{v['total']} 平均誤差 #{v['meanError']&.round(2)}"
  puts "   測り直し: #{cal['remeasured']}" if cal["remeasured"].present?
  unless points.first["f"].key?("eh")
    puts "   初期版（目の位置を虹彩の枠内比で測っていた版）の記録のため比較対象外"
    next
  end
  SETS.each do |name, (x_keys, y_keys)|
    missing = x_keys + y_keys - points.first["f"].keys
    if missing.any?
      puts format("   %-44s （この記録には %s がないため比較不可）", name, missing.uniq.join(","))
      next
    end
    RIDGES.each do |ridge|
      puts format("   %-44s ridge=%.1f  左右 %.2f  上下 %.2f", name, ridge,
                  loo_error(points, x_keys, "u", ridge), loo_error(points, y_keys, "v", ridge))
    end
  end
end
