# ポスターの実例の図（図4・図5）に使う数値を、実機のキャリブレーションの記録から書き出す。
#
#   bin/rails runner poster_figures/export_example.rb
#
# 使う記録: モデル v7 で「良好」になった最新のキャリブレーション（GAZE_RIDGE_REGRESSION.md の実例と同じ）。
# 計算は player.html.erb の buildModel / predict と同じ（9点で標準化、λ = 1、顔の向きの行の重み 0.3）。
require "json"

X_KEYS = %w[eh yaw].freeze
Y_KEYS = %w[ev open pitch eh].freeze
FEATURES = %w[eh ev yaw pitch open].freeze
LAMBDA = 1.0
HEAD_ROW_WEIGHT = 0.3

cal = TimestampEvent.where(event_type: "gaze_calibration").order(id: :desc).limit(200)
                    .map { |e| JSON.parse(e.additional_data)["calibration"] }
                    .find { |c| c.dig("model", "version") == 7 && c.dig("model", "quality") == "good" }
abort "v7 で良好なキャリブレーションの記録がありません" unless cal

points = cal["points"]
head = cal["headPoses"].select { |h| h["used"] }
mean = FEATURES.to_h { |k| v = points.map { |p| p["f"][k] }; [ k, v.sum / v.size ] }
std = FEATURES.to_h do |k|
  v = points.map { |p| p["f"][k] }
  sd = Math.sqrt(v.sum { |x| (x - mean[k])**2 } / v.size)
  [ k, sd > 1e-6 ? sd : 1 ]
end
z = ->(f, keys) { keys.map { |k| (f[k] - mean[k]) / std[k] } }

def solve(a, b)
  n = b.size
  m = a.map.with_index { |row, i| row + [ b[i] ] }
  n.times do |c|
    p = (c...n).max_by { |r| m[r][c].abs }
    m[c], m[p] = m[p], m[c]
    n.times do |r|
      next if r == c
      k = m[r][c] / m[c][c]
      (c..n).each { |j| m[r][j] -= k * m[c][j] }
    end
  end
  m.map.with_index { |row, i| row[n] / row[i] }
end

fit = lambda do |rows, weights, keys, axis|
  n = keys.size + 1
  a = Array.new(n) { |r| Array.new(n) { |c| (r == c && r < n - 1) ? LAMBDA : 0.0 } }
  b = Array.new(n, 0.0)
  rows.each_with_index do |p, i|
    x = z.(p["f"], keys) + [ 1 ]
    n.times do |r|
      n.times { |c| a[r][c] += weights[i] * x[r] * x[c] }
      b[r] += weights[i] * x[r] * p[axis]
    end
  end
  solve(a, b)
end

head_rows = head.map { |h| { "u" => 0, "v" => 0, "f" => h["row"]["f"] } }
with_head = fit.(points + head_rows, points.map { 1.0 } + head_rows.map { HEAD_ROW_WEIGHT }, X_KEYS, "u")
without_head = fit.(points, points.map { 1.0 }, X_KEYS, "u")
wy = fit.(points + head_rows, points.map { 1.0 } + head_rows.map { HEAD_ROW_WEIGHT }, Y_KEYS, "v")
model = cal["model"]
raise "記録の重みと一致しません" unless with_head.zip(model["wx"]).all? { |a, b| (a - b).abs < 1e-9 }

# 図4: 顔を左・右に向けたまま中央を見たときの、左右 u の各項の寄与
contributions = head.select { |h| %w[left right].include?(h["key"]) }.flat_map do |h|
  zx = z.(h["row"]["f"], X_KEYS)
  [ [ "with", with_head ], [ "without", without_head ] ].map do |name, w|
    { pose: h["key"], model: name, eye: zx[0] * w[0], head: zx[1] * w[1], intercept: w[2],
      total: zx[0] * w[0] + zx[1] * w[1] + w[2], weights: w }
  end
end

# 図5: 確認5点の目標と予測。右上は途中の値も出す
predict_steps = lambda do |f|
  zx = z.(f, X_KEYS)
  zy = z.(f, Y_KEYS)
  u0 = zx.each_with_index.sum { |v, i| v * model["wx"][i] } + model["wx"].last
  v0 = zy.each_with_index.sum { |v, i| v * model["wy"][i] } + model["wy"].last
  s = model["ref"]["iod"] / f["iod"]
  du = (f["hx"] - model["ref"]["hx"]) / model["halfScreenCm"]["w"]
  dv = (f["hy"] - model["ref"]["hy"]) / model["halfScreenCm"]["h"]
  { formula: [ u0, v0 ], distance: [ u0 * s, v0 * s ], final: [ u0 * s + du, v0 * s + dv ], scale: s, shift: [ du, dv ] }
end
validation = cal["validation"].map do |v|
  steps = predict_steps.(v["f"])
  raise "予測が記録と一致しません" unless (steps[:final][0] - v["predicted"]["u"]).abs < 1e-9
  { expect: v["expect"], got: v["got"], target: [ v["target"]["u"], v["target"]["v"] ], error: v["error"], steps: steps }
end

out = {
  recorded_at: Time.at(cal["time"] / 1000).strftime("%Y-%m-%d %H:%M"),
  viewport: cal["viewport"],
  mean_error: model.dig("validation", "meanError"),
  hits: model.dig("validation", "hits"),
  total: model.dig("validation", "total"),
  contributions: contributions,
  validation: validation
}
path = File.join(__dir__, "example_data.json")
File.write(path, JSON.pretty_generate(out))
puts "wrote #{path}"
contributions.each { |c| puts format("  %-5s %-7s 目 %+.3f 顔 %+.3f 切片 %+.3f → u %+.3f", c[:pose], c[:model], c[:eye], c[:head], c[:intercept], c[:total]) }
validation.each { |v| puts format("  %-12s 目標 (%+.3f, %+.3f) 予測 (%+.3f, %+.3f) %s", v[:expect], *v[:target], *v[:steps][:final], v[:got]) }
