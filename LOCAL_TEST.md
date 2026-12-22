# 手元（WSL）で変更を試す手順

本番（Render）に入れる前に、ブランチの変更を自分のPCで試すための手順です。
手元のデータベースは本番とは別の空のもので、本番のデータには一切触れません。

- 準備のスクリプト: `bin/dev-setup`
- テスト用データ: `lib/tasks/dev.rake`（`bin/rails dev:seed` / `bin/rails dev:reset`）
- テスト用の動画: `db/dev_fixtures/sample_lecture.mp4`（90秒、画面に再生位置の秒数が出る）

---

## 1. 初回だけ: Ruby の準備

WSL の Ubuntu で実行します。`ruby -v` が `3.4.1` なら 1-3 まで飛ばしてかまいません。

### 1-1. 必要なパッケージ

```bash
sudo apt update
sudo apt install -y git curl build-essential autoconf libssl-dev libyaml-dev zlib1g-dev libffi-dev libgmp-dev libsqlite3-dev
```

### 1-2. rbenv（Ruby のバージョン管理）

```bash
git clone https://github.com/rbenv/rbenv.git ~/.rbenv
git clone https://github.com/rbenv/ruby-build.git ~/.rbenv/plugins/ruby-build
echo 'eval "$(~/.rbenv/bin/rbenv init - bash)"' >> ~/.bashrc
exec bash
```

### 1-3. Ruby 3.4.1 と bundler

```bash
rbenv install 3.4.1      # 数分かかります
rbenv global 3.4.1
gem install bundler
ruby -v                  # ruby 3.4.1 と出ればOK
```

---

## 2. 初回だけ: このブランチを取ってきて準備する

すでに `OndemandViewerclass` フォルダがある場合は、そこで実行します。

```bash
cd ~/OndemandViewerclass          # フォルダの場所に合わせて変えてください
git status                        # 未コミットの変更がないか確認（あれば commit か git stash）
git fetch origin
git switch dev/local-test-env
bin/dev-setup
```

フォルダがまだない場合は、先に `git clone https://github.com/Huteikei11/OndemandViewerclass.git` してから同じ手順です。

`bin/dev-setup` は次をまとめて行います。

1. gem のインストール（`bundle install`）
2. 開発用DB（`storage/development.sqlite3`）の作成とマイグレーション
3. テスト用データの投入（何度実行しても同じ状態になります）

---

## 3. サーバーを起動して開く

```bash
bin/rails server
```

Windows の Chrome で **http://localhost:3000** を開きます。
止めるときはターミナルで `Ctrl + C` です。

Chrome から開けないときは、いったん止めて次で起動し直してください。

```bash
bin/rails server -b 0.0.0.0
```

### ログインに使うアカウント（手元専用の仮のもの）

| 種類 | メールアドレス | パスワード |
|---|---|---|
| 管理者 | admin@local.test | localtest123 |
| 受講者 | student@local.test | localtest123 |

### 入っている動画（どちらも90秒、問題は 0:15・0:35・1:00 の3問）

| 動画 | 設定 |
|---|---|
| 手元テスト：動画だけの画面 | 動画だけの画面、「問題を表示」ボタン方式、？ボタン、視聴完了ボタン、視線・集中度の記録あり |
| 手元テスト：通常の画面 | 従来のレイアウト、「問題を表示」ボタン方式、？ボタン、視聴完了ボタン、記録なし |

問題は〇×・選択・自由記述が1問ずつです。設定は管理者でログインして編集画面から自由に変えてかまいません。

### カメラ・集中度について

`http://localhost` は Chrome が安全な接続として扱うので、カメラの許可を求められ、集中度まで試せます。
カメラを使うのは Windows 側の Chrome なので、WSL 側の設定はいりません。
（MediaPipe はネットから読み込むので、インターネットにはつながっている必要があります。）

---

## 4. 試したいブランチに切り替える

サーバーを起動したまま、別のターミナルで切り替えます。

```bash
git status                         # 未コミットの変更がないか確認
git fetch origin
git switch feature/question-stay-open
```

Chrome でページを再読み込みすると、そのブランチの画面になります。
データベースは切り替えてもそのまま残るので、同じアカウント・動画で試せます。

次のときだけ、サーバーを `Ctrl + C` で止めてから実行し、起動し直してください。

- `Gemfile` が変わっている → `bundle install`
- `db/migrate` にファイルが増えている → `bin/rails db:migrate`

終わったら元に戻します。

```bash
git switch dev/local-test-env
```

### 例: 問題表示の変更（feature/question-stay-open）を試す

マイグレーションは不要です。受講者でログインし、「手元テスト：動画だけの画面」を開きます。

1. 0:15 で「問題を表示」ボタンが出る → 押す
2. 問題が出たあと、背景が暗くならず、再生バーでスキップや再生ができる
3. 回答すると結果と解説が出たままになり、「動画に戻る」を押すと閉じて再生が続く
4. 0:35（選択問題）、1:00（自由記述）でも同じように動く

同じ問題をもう一度試したいときは、下の「データベースを作り直す」でまっさらにできます。

---

## 5. データベースを作り直す

試しているうちにデータが散らかったら、まっさらな状態に戻せます（消えるのは手元のテストデータだけです）。

```bash
git switch dev/local-test-env
bin/dev-setup --reset
```

`bin/dev-setup` と `bin/rails dev:seed` / `dev:reset` は、このブランチ（または main に入れた後のブランチ）でだけ使えます。
ほかのブランチにいるときは、いったん `dev/local-test-env` に戻してから実行してください。

---

## 気をつけること

- 手元で試したブランチを main に入れると Render に自動で反映されます。実験中は入れないでください。
- `bin/dev-setup` と `dev:*` は開発環境専用で、`RAILS_ENV=production` では止まるようにしてあります。
- 手元のDBやアップロードした動画は `storage/` に置かれ、git には入りません。
