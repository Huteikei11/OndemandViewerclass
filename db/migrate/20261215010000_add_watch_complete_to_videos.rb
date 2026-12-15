class AddWatchCompleteToVideos < ActiveRecord::Migration[8.0]
  # 列を足すだけ（既存の行・列は変更しない）
  def change
    add_column :videos, :watch_complete_button, :boolean, default: false, null: false,
               comment: "動画の終わりで「視聴完了」ボタンを表示するか"
    add_column :videos, :post_test_url, :string,
               comment: "視聴完了後に開く視聴後テスト（Googleフォームなど）のURL"
    add_column :videos, :post_test_id_entry, :string,
               comment: "視聴後テストに受講者を識別する値を事前入力するときのGoogleフォームの項目名（entry.数字）。空なら何も渡さない"
  end
end
