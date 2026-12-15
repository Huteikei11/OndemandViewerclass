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
end
