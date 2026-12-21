require "json"

# 視聴完了ボタンの「視聴範囲」を、再開前のページも含めたセッション全体で数えるための補助。
#
# ブラウザは、そのページで再生した秒（動画の何秒目を再生したか）を "0-14,20-35" のような
# 範囲の文字列にして、session_end と watch_complete の追加データ（watchedRanges）に入れる。
# 再開したページを開くとき、同じセッションのそれらを合わせて返し、ブラウザ側で続きから数える。
# 以前は再開後のページで再生した分しか数えていなかった（coverageScope: this_page_load）。
module WatchCoverage
  module_function

  MAX_SECONDS = 6 * 60 * 60 # 6時間より先の秒は捨てる（壊れた値で大きな配列を作らないため）
  RANGE = /\A(\d{1,6})(?:-(\d{1,6}))?\z/

  # "0-14,20-35" → 秒の配列。形の合わない部分は無視する
  def parse(str)
    return [] unless str.is_a?(String)
    seconds = []
    str.split(",").each do |part|
      m = RANGE.match(part.strip)
      next unless m
      a = m[1].to_i
      b = (m[2] || m[1]).to_i
      next if b < a
      b = [ b, MAX_SECONDS - 1 ].min
      next if a > b
      seconds.concat((a..b).to_a)
    end
    seconds
  end

  # 秒の配列 → "0-14,20-35"
  def encode(seconds)
    sorted = seconds.uniq.sort
    return "" if sorted.empty?
    ranges = []
    start = prev = sorted.first
    sorted.drop(1).each do |s|
      if s == prev + 1
        prev = s
      else
        ranges << (start == prev ? start.to_s : "#{start}-#{prev}")
        start = prev = s
      end
    end
    ranges << (start == prev ? start.to_s : "#{start}-#{prev}")
    ranges.join(",")
  end

  # timestamp_events の additional_data（JSON文字列またはHash）の並びから、watchedRanges を合わせる
  def merge(additional_data_list)
    seconds = []
    Array(additional_data_list).each do |raw|
      data = raw.is_a?(Hash) ? raw : (JSON.parse(raw.to_s) rescue nil)
      next unless data.is_a?(Hash)
      seconds.concat(parse(data["watchedRanges"]))
    end
    encode(seconds)
  end
end
