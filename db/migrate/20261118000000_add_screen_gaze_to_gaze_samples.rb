class AddScreenGazeToGazeSamples < ActiveRecord::Migration[8.0]
  def change
    # キャリブレーション後の画面上の位置。画面中央 = 0、左右・上下の端 = ±1（右・下が正）。未キャリブレーションは NULL
    add_column :gaze_samples, :screen_x, :float, comment: "キャリブレーション後の画面上の位置 X（中央0・端±1、右が正）"
    add_column :gaze_samples, :screen_y, :float, comment: "キャリブレーション後の画面上の位置 Y（中央0・端±1、下が正）"
    add_column :gaze_samples, :screen_vx, :float, comment: "screen_x の速度（1秒あたり）"
    add_column :gaze_samples, :screen_vy, :float, comment: "screen_y の速度（1秒あたり）"
  end
end
