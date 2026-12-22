# 手元（WSL など）の開発環境だけで使うテスト用データ。
# 本番では動かないようにしてある。手順は LOCAL_TEST.md を参照。
#
#   bin/rails dev:seed   … テスト用ユーザー・動画・問題を入れる（何度実行しても同じ状態になる）
#   bin/rails dev:reset  … 開発用DBを消して作り直し、dev:seed まで行う
module DevLocalSeed
  # 手元専用の仮パスワード。本番のアカウントやパスワードは使わない。
  DEV_PASSWORD = "localtest123".freeze
  DEV_ADMIN_EMAIL = "admin@local.test".freeze
  DEV_STUDENT_EMAIL = "student@local.test".freeze
  DEV_VIDEO_FILE = File.expand_path("../../db/dev_fixtures/sample_lecture.mp4", __dir__)

  def self.upsert_dev_user(email, name, admin:)
    user = User.find_or_initialize_by(email: email)
    user.name = name
    user.admin = admin
    user.password = DEV_PASSWORD
    user.password_confirmation = DEV_PASSWORD
    user.save!
    user
  end

  def self.upsert_dev_video(creator, title:, **settings)
    video = Video.find_or_initialize_by(title: title, creator: creator)
    video.assign_attributes(settings.merge(is_private: false, duration: 90))
    unless video.video_file.attached?
      video.video_file.attach(
        io: StringIO.new(File.binread(DEV_VIDEO_FILE)),
        filename: "sample_lecture.mp4",
        content_type: "video/mp4"
      )
    end
    video.save!
    video
  end

  # 問題は毎回入れ直す（回答記録ごと消えるのは手元のテストデータだけ）
  def self.replace_dev_questions(video)
    video.questions.destroy_all

    video.questions.create!(
      content: "（テスト）この動画は手元の確認用である。",
      question_type: "true_false",
      answer: "○",
      time_position: 15,
      show_answer: true,
      show_explanation: true,
      explanation: "手元環境のシードで入れた〇×問題です。"
    )

    multiple = video.questions.create!(
      content: "（テスト）画面の中央に出ている数字は何を表している？",
      question_type: "multiple_choice",
      answer: "multiple_choice",
      time_position: 35,
      show_answer: true,
      show_explanation: true,
      explanation: "数字は再生位置（秒）です。"
    )
    [ [ "再生位置（秒）", true ], [ "残り時間", false ], [ "集中度", false ] ].each do |content, correct|
      multiple.options.create!(content: content, is_correct: correct)
    end

    video.questions.create!(
      content: "（テスト）気づいたことを自由に書いてください。",
      question_type: "free_response",
      answer: "",
      time_position: 60,
      show_answer: false,
      show_explanation: false
    )
  end
end

namespace :dev do
  task :guard do
    unless Rails.env.development? || Rails.env.test?
      abort "dev:* は開発環境専用です（いまは RAILS_ENV=#{Rails.env}）。本番では実行できません。"
    end
  end

  desc "手元テスト用のユーザー・動画・問題を入れる（開発環境のみ）"
  task seed: [ :guard, :environment ] do
    admin = DevLocalSeed.upsert_dev_user(DevLocalSeed::DEV_ADMIN_EMAIL, "手元テスト管理者", admin: true)
    DevLocalSeed.upsert_dev_user(DevLocalSeed::DEV_STUDENT_EMAIL, "手元テスト受講者", admin: false)

    popup = DevLocalSeed.upsert_dev_video(
      admin,
      title: "手元テスト：動画だけの画面",
      description: "動画だけの画面＋「問題を表示」ボタン方式。問題表示まわりの確認用（手元専用のテストデータ）。",
      question_popup: true,
      question_reveal_button: true,
      confusion_button: true,
      watch_complete_button: true,
      record_gaze: true,
      gaze_calibration: false
    )

    normal = DevLocalSeed.upsert_dev_video(
      admin,
      title: "手元テスト：通常の画面",
      description: "従来のレイアウト＋「問題を表示」ボタン方式。カメラ・集中度は記録しない（手元専用のテストデータ）。",
      question_popup: false,
      question_reveal_button: true,
      confusion_button: true,
      watch_complete_button: true,
      record_gaze: false,
      gaze_calibration: false
    )

    [ popup, normal ].each { |video| DevLocalSeed.replace_dev_questions(video) }

    puts <<~MSG

      == 手元テスト用データを入れました ==
      管理者: #{DevLocalSeed::DEV_ADMIN_EMAIL} / #{DevLocalSeed::DEV_PASSWORD}
      受講者: #{DevLocalSeed::DEV_STUDENT_EMAIL} / #{DevLocalSeed::DEV_PASSWORD}
      動画:   #{popup.title}（id #{popup.id}） / #{normal.title}（id #{normal.id}）
              90秒、問題は 0:15・0:35・1:00 の3問
      ブラウザ: http://localhost:3000
    MSG
  end

  desc "開発用DBを消して作り直し、テスト用データを入れる（開発環境のみ）"
  task reset: :guard do
    Rake::Task["db:drop"].invoke
    Rake::Task["db:prepare"].invoke
    # アップロード済み動画ファイル（storage/ の下の2文字フォルダ）も片付ける
    Dir.glob(Rails.root.join("storage", "??")).each { |dir| FileUtils.rm_rf(dir) }
    Rake::Task["dev:seed"].invoke
  end
end
