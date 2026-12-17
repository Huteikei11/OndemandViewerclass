class AddQuestionPopupToVideos < ActiveRecord::Migration[8.0]
  # 列を足すだけ（既存の行・列は変更しない）。既存の動画はオフ（従来どおり右側に問題・メモ欄）
  def change
    add_column :videos, :question_popup, :boolean, default: false, null: false,
               comment: "再生画面を動画だけにし、問題は出題時だけ画面中央のポップアップで出すか（メモ欄は出さない）"
  end
end
