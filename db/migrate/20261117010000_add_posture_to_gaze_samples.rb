class AddPostureToGazeSamples < ActiveRecord::Migration[8.0]
  def change
    add_column :gaze_samples, :posture_shift, :float,
               comment: "キャリブレーション時からの姿勢のずれ（距離・平行移動・首の傾きの最大値を閾値で割った値。1以上で大きい）"
    add_column :gaze_samples, :distance_ratio, :float, comment: "画面との距離の比（キャリブレーション時=1、近づくと1未満）"
    add_column :gaze_samples, :head_shift_cm, :float, comment: "頭の平行移動の大きさ（cm）"
    add_column :gaze_samples, :head_roll_deg, :float, comment: "首の傾きの変化（度、時計回りが正）"
    add_column :videos, :gaze_recalibrate_on_question, :boolean, default: false, null: false,
               comment: "問題の出題時に姿勢のずれが大きければ、簡易な再キャリブレーションを行うか"
  end
end
