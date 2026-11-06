class AddQuestionRevealButtonToVideos < ActiveRecord::Migration[8.0]
  def change
    add_column :videos, :question_reveal_button, :boolean, default: false, null: false,
               comment: "問題時刻に「問題を表示」ボタンを挟み、反応時間を計測するか"
  end
end
