require "test_helper"

# 「動画だけの画面にし、問題は出題時だけポップアップで出す」オプション（videos.question_popup）
# 再生画面の出し分けと、編集画面での保存を確かめる。表示の切り替え（JS）は jsdom の別テストで確かめている
class QuestionPopupTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  # このテストは fixtures を使わない（既存の雛形 fixtures は列が足りず読み込めないため）
  self.fixture_table_names = []

  setup do
    # Rails 8 はルートを遅れて読むので、Devise の sign_in の前に読み込んでおく
    Rails.application.try(:reload_routes_unless_loaded)
    @owner = User.create!(email: "owner-popup@example.test", password: "password123", name: "講師", admin: true)
    @video = Video.new(title: "ポップアップ確認", creator: @owner)
    @video.video_file.attach(io: StringIO.new("not really a video"), filename: "clip.mp4", content_type: "video/mp4")
    @video.save!
    sign_in @owner
  end

  test "既存の動画と同じく、初期値はオフ" do
    assert_equal false, @video.reload.question_popup
  end

  test "オフ: 右側に問題・メモ欄が並ぶ従来の画面" do
    get player_video_path(@video)
    assert_response :success
    assert_select ".video-player-container.question-popup-mode", count: 0
    assert_select ".video-player-container .side-panel #question-section"
    assert_select ".notes-section #note-textarea"
    # 動画だけの全画面は従来どおり出す（ダウンロードとピクチャーインピクチャーはどちらの画面でも出さない）
    assert_select "video#video-player[controlslist=nodownload]"
    assert_select "video#video-player[disablepictureinpicture]"
    assert_includes response.body, "const QUESTION_POPUP = false;"
    # ナビバー・情報欄を細くする印は付かない（従来どおりの大きさ）
    assert_select "body.video-only-mode", count: 0
    assert_select "body[class]", count: 0
  end

  test "オン: 動画だけの画面。問題欄は同じ要素のままポップアップ用の印が付く" do
    @video.update!(question_popup: true)
    get player_video_path(@video)
    assert_response :success
    assert_select ".video-player-container.question-popup-mode .side-panel #question-section"
    # 回答の仕組みは従来と同じ要素を使う
    %w[question-prompt question-reveal-btn question-display tf-submit mc-submit fr-submit result-message].each do |id|
      assert_select "##{id}", 1, "##{id} がない"
    end
    # 動画だけの全画面（ポップアップが隠れる）は出さない
    assert_select "video#video-player[controlslist='nodownload nofullscreen']"
    assert_select "video#video-player[disablepictureinpicture]"
    assert_includes response.body, "const QUESTION_POPUP = true;"
    # 上のナビバーと動画の下の情報欄を細くして、動画に使える高さを広げる
    assert_select "body.video-only-mode"
  end

  test "ほかのページの body には印が付かない" do
    @video.update!(question_popup: true)
    get edit_video_path(@video)
    assert_response :success
    assert_select "body[class]", count: 0
  end

  test "編集画面にチェックボックスがあり、保存できる" do
    get edit_video_path(@video)
    assert_response :success
    assert_select "input[type=checkbox][name='video[question_popup]']"

    patch video_path(@video), params: { video: { question_popup: "1" } }
    assert_equal true, @video.reload.question_popup

    patch video_path(@video), params: { video: { question_popup: "0" } }
    assert_equal false, @video.reload.question_popup
  end
end
