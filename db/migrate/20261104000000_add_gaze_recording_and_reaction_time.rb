class AddGazeRecordingAndReactionTime < ActiveRecord::Migration[8.0]
  def change
    add_column :videos, :record_gaze, :boolean, default: false, null: false, comment: "視線データを記録するか"

    add_column :user_responses, :reaction_time, :integer, comment: "問題時刻→「問題を表示」押下までの時間（ミリ秒）"

    create_table :gaze_samples do |t|
      t.references :learning_session, null: false, foreign_key: true
      t.bigint  :recorded_at_ms, null: false, comment: "記録時刻（UNIXエポック ミリ秒）"
      t.float   :session_elapsed
      t.float   :video_time
      t.float   :gaze_x
      t.float   :gaze_y
      t.float   :velocity_x, comment: "px/s"
      t.float   :velocity_y, comment: "px/s"
      t.float   :concentration_score
      t.boolean :face_detected
      t.string  :video_state
    end
    add_index :gaze_samples, [ :learning_session_id, :recorded_at_ms ]
  end
end
