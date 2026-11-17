class AddGazeCalibrationAndRegion < ActiveRecord::Migration[8.0]
  def change
    add_column :videos, :gaze_calibration, :boolean, default: false, null: false,
               comment: "動画を開いたときに視線キャリブレーションを行い、見ている領域を判定するか"
    add_column :gaze_samples, :gaze_region, :string, limit: 20,
               comment: "見ている領域（center / top_left ... / off_top ... / no_face）。未キャリブレーション時は NULL"
  end
end
