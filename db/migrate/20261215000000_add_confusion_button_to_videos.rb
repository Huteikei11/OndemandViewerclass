class AddConfusionButtonToVideos < ActiveRecord::Migration[8.0]
  def change
    add_column :videos, :confusion_button, :boolean, default: false, null: false,
               comment: "受講者がわかりにくい箇所を講師に伝える「？」ボタンを表示するか"
  end
end
