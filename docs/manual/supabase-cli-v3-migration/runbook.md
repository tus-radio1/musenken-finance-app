# Supabase CLI 3.6.0 移行 実行手順書（#111）

Issue: #111「Supabase CLI を v3 に移行する」
PR のブランチ: `chore/issue-111-supabase-cli-v3`（`develop` 向け）

各ステップのチェックボックスに印を付けながら、上から順に進めます。「期待する結果」と違ったら、そこで止めて「失敗時の切り分け」を見ます。

## 1. 概要

Supabase CLI を 2.x から 3.6.0 に上げます。バージョンは、npm の `supabase`、`ci.yml` の `setup-cli` 3 か所、`backup.yml` の 1 か所のすべてを `3.6.0` の完全固定にそろえます。

PR で変わるもの:

- `supabase/config.toml`: `[inbucket]` を `[local_smtp]` に変更（v3 は `[inbucket]` を受け付けません。v2.108.0 以降は `[local_smtp]` を読めます）。
- `.github/workflows/ci.yml` の `deploy-db`: `db push --dry-run --remote` と `db push --yes --remote` に変更。v3 の `db push` は `--remote` を付けないとローカルのスタックを対象にします。`deploy-db` にはローカルのスタックが無いので、付け忘れると失敗します（黙って別の場所に適用されることはありません）。
- `lib/database.types.ts`: 3.6.0 で再生成。差分は `v_ledger_transactions` ビューの 1 行（11 列が non-null になる）だけです。
- `supabase/migrations/20261221100000_issue111_cli_v3_deploy_probe.sql`: 中身が `SELECT 1;` だけの何もしないマイグレーション（以下「プローブ」）。
- 手順を書いたドキュメント（`staging-setup.md`、`ci-cd.md`、`testing-ci.md`、`backup-restore.md`）。

プローブを入れる理由: `deploy-db` はマイグレーションが変わったときしか動きません。マイグレーションの無い PR だけでは、v3 の `db push --remote` が staging でも本番でも実行されず、次に本物のマイグレーションが来た時に初めて試されることになります。プローブがあれば、staging（`develop` へのマージ）と本番（`main` へのリリース）の両方で、CI と同じ経路を確かめられます。

この PR では対象外にしたもの（v3 では警告が出るだけで、v4 で削除されます）: `--local`、`--db-url`、`enable_signup`。v2 と v3 のどちらでも同じコマンドで動くので、ロールバックを難しくしないよう別 Issue（v4 対応）に回します。その後 #276 で置き換えました（ロールバック時の注意は 6 を参照）。

## 2. 事前確認

### 2.1 マイグレーションのタイムスタンプが最新であること

`db push` は、リモートの最後のマイグレーションより前に並ぶ新規ファイルを拒否します。マージの直前に毎回確認します。

- [ ] 最新の状態を取得し、`develop` の最新マイグレーションを確認する

```bash
git fetch origin
git ls-tree --name-only origin/develop supabase/migrations/ | tail -3
```

期待する結果: 一覧の最後が、この PR のプローブ `20261221100000_issue111_cli_v3_deploy_probe.sql` より小さい版である（作成時点の最新は `20261220100000`）。

- [ ] 他の PR が先にマージされ、プローブより大きい版が `develop` に入っていたら、プローブをリネームする

```bash
git switch chore/issue-111-supabase-cli-v3
git mv supabase/migrations/20261221100000_issue111_cli_v3_deploy_probe.sql \
       supabase/migrations/<最新より大きい版>_issue111_cli_v3_deploy_probe.sql
git commit -m "プローブ用マイグレーションの版を繰り上げる（#111）"
git push
```

期待する結果: PR の `db` ジョブにある「Check migration order and immutability」が成功する。プローブはまだどの環境にも適用されていないので、リネームしてよいです。1 つでも環境に適用された後は、リネームも内容の変更もできません。

### 2.2 `.env.local` に CLI の設定を上書きする変数が無いこと

v3 は `.env.local` などの環境ファイルの `SUPABASE_*` を、`config.toml` の設定の上書きとして読みます。アプリ用の変数以外があると、ローカルの CLI が失敗したり設定が変わったりします。この確認は、`.env.local` を読めないエージェントの代わりに、あなたが行います。

- [x] リポジトリのルートで実行する（2026-12-14 確認済み）

```bash
grep -o '^SUPABASE_[A-Z_]*' .env.local
```

期待する結果: アプリ用の変数だけが出る（または何も出ない）。`SUPABASE_AUTH_...` のような `SUPABASE_<セクション>_<キー>` の形が出たら、その行を削除するか名前を変えます。

2026-12-14 の結果: `SUPABASE_SERVICE_KEY` と `SUPABASE_SERVICE_ROLE_KEY` の 2 つだけでした。`config.toml` に `service` というセクションは無いので、上書きには使われません。ローカルの検証（3.6.0）も、この `.env.local` がある状態で成功しています。

### 2.3 PR の CI がすべて成功していること

- [ ] PR の Checks で `app`、`db`、`e2e` がすべて緑である

期待する結果: `db` ジョブの「Check generated types drift」が成功している（v3 の出力と `lib/database.types.ts` が一致している証拠）。「Backup smoke test」も成功している（`smoke-test.sh` が v3 でダンプまで動いた証拠）。

## 3. staging（`develop` へのマージ）

- [ ] PR を `develop` にマージする
- [ ] `develop` への push で動いた CI の実行を開く（Actions → CI → ブランチ `develop`）
- [ ] `app`、`db`、`e2e`、`db-changes`、`deploy-gate` が成功し、`deploy-db`（staging）が動き出すのを待つ

期待する結果: `db-changes` が「差分あり」と判定する（プローブがあるため）。`deploy-db` の Environment は `staging` で、承認は不要。

- [ ] `deploy-db` のログで、次を確認する

| ステップ | 期待する結果 |
|----------|--------------|
| `Set up job` / `supabase/setup-cli@v3` | `3.6.0` がインストールされる |
| `supabase link --project-ref ...` | 成功する（終了コード 0） |
| `supabase db push --dry-run --remote` | `Target:` の行がホスト側を指す（プロジェクト ref はマスクされて `***` と表示される）。適用予定の一覧は `20261221100000_issue111_cli_v3_deploy_probe.sql` だけ（リネームした場合はその名前） |
| `supabase db push --yes --remote` | `Applying migration ..._issue111_cli_v3_deploy_probe.sql...` の後に成功で終わる |

- [ ] Supabase MCP の `list_migrations` で staging（ref: `gygyuqivcvwgvyuekqvy`）を読み取り、確認する（読み取りだけで、書き込みはしません）

期待する結果: 一覧の最後が `20261221100000`（`issue111_cli_v3_deploy_probe`）で、その前の最新が `20261220100000`（#267 の `issue267_cash_counts`）のまま。

## 4. 本番（`main` へのリリース）

- [ ] 手順 3 がすべて成功していることを確認してから、`develop` → `main` のリリース PR を作る
  - タイトル: `リリース: Supabase CLI を 3.6.0 に上げる（#111）`（直近のリリース PR #261・#263 の形式に合わせています）
  - 本文に次を入れる: `Closes #111`、リリース内容、DB の節（プローブのマイグレーション名、中身は `SELECT 1;` のみで、テーブル・関数・ポリシーの変更なし、staging で適用・確認済み）、「`deploy-db` で Production の承認が必要」
- [ ] リリース PR の CI が緑であることを確認し、`main` にマージする
- [ ] マージの約 10 分後、`main` の CI の実行で `deploy-db`（production）が承認待ちになる。承認する前に、`deploy-tip-check` が通る状態（`main` の先頭が自分のマージコミットのまま）であることを確認する
- [ ] **あなたが**、`deploy-db` ジョブの画面から Production の Environment を承認する

期待する結果: 承認の操作は、これまでと変わりません（Issue の完了条件）。

- [ ] `deploy-db` のログで、手順 3 と同じ表の 4 項目を確認する

期待する結果: `db push --dry-run --remote` の適用予定がプローブだけで、`db push --yes --remote` が成功する。

- [ ] Supabase MCP の `list_migrations` で本番（ref: `csphhemmhzayyhlasirc`）を読み取り、確認する

期待する結果: 一覧の最後が `20261221100000`（`issue111_cli_v3_deploy_probe`）。

## 5. 事後

### 5.1 バックアップの初回実行（あなたの判断が必要）

毎週日曜 18:17 UTC の `backup.yml` が、初めて v3 でダンプします。次の定期実行を待ってもよいですが、今のうちに 1 回確かめるなら手動で実行します。手動実行でも、通常と同じ暗号化バックアップが外部ストレージに書き込まれます（実行するかどうかはあなたが決めます）。

- [ ] `main` へのリリースが済んだ後に、Actions → Backup → Run workflow（ブランチ `main`）で実行する
- [ ] 実行が成功し、Healthchecks に成功の ping が届いていることを確認する

期待する結果: 全ステップが緑で、Healthchecks が緑になる。ダンプの検査（`check-dump.sh`）が通る。失敗したら、「失敗時の切り分け」の B 系を見ます。バックアップが取れていない状態なので、早めに対処します。

### 5.2 開発者のローカル環境

`npm run db:*` と `npx supabase ...` は、`npm ci`（または `npm install`）の後は 3.6.0 になります。何もしなくて構いません。

グローバルの `supabase` コマンドを直接使う人は、更新します。この環境では Homebrew で入っています（`which supabase` が `/home/linuxbrew/.linuxbrew/bin/supabase`、現在 2.121.0）。

```bash
npm ci
brew upgrade supabase
supabase --version        # 3.6.0 になること
```

古いままのグローバル CLI でも `[local_smtp]` は読めますが、`gen types` の出力が v2 の形になり、CI の型のドリフト検査で失敗します。型を生成するときは `npm run db:types` を使います。

- [ ] 自分のローカルスタックを、3.6.0 で再起動する

```bash
npm run db:stop
npm run db:start
npm run db:reset
```

期待する結果: 起動時に `[inbucket]` のエラーは出ません。`enable_signup` の非推奨の警告（`auth.email.enable_signup is deprecated ...`）は出ます。v4 対応までの間は問題ありません。#276 で `enabled` に置き換えた後は、この警告も出ません。

### 5.3 Issue のクローズ

- [ ] リリース PR の本文の `Closes #111` により、`main` へのマージで #111 が自動的に閉じることを確認する（閉じていなければ手動で閉じる）
- [ ] v4 対応の別 Issue を作る（`--local` の削除、`--db-url` を `--remote=<url>` へ、`enable_signup` を `enabled` へ）→ #276

## 6. ロールバック

バージョンだけを戻す方法は使えません。v2 の `db push` には `--remote` が無く、`deploy-db` が失敗するためです。PR 全体を `git revert` します。

#276 が入った後に戻す場合は、先に #276 の PR も revert します。#276 で入れた `db dump --remote=<url>`（`scripts/backup/dump-db.sh`）は v2 にありません。

- [ ] 新しいブランチで、PR のマージコミットを revert する（`develop` の場合は `develop` 向け、`main` に出た後なら `develop` → `main` の順に PR を出す）

```bash
git switch -c revert/issue-111-supabase-cli-v3 origin/develop
git revert -m 1 <マージコミットの SHA>
```

- [ ] プローブのマイグレーションが、いずれかの環境に適用済みなら、revert の結果からそのファイルを残す（revert で消すと、マイグレーション履歴とファイルが食い違い、`db push` と `check-migrations.sh` が失敗する）

```bash
git checkout origin/develop -- supabase/migrations/20261221100000_issue111_cli_v3_deploy_probe.sql
```

- [ ] `lib/database.types.ts` が v2 の出力に戻っていることを確認する（revert で戻る）。この PR のあとで型を再生成する PR が入っていた場合は、CI の `setup-cli` と同じ v2（`2.120.0`）で再生成する: `npx -y supabase@2.120.0 gen types typescript --local > lib/database.types.ts`

期待する結果: PR の CI が緑になる。失敗した `db push` はマイグレーションごとに取り消されるので、原因を直した後に `deploy-db` ジョブを再実行すれば再試行できます。

## 7. 失敗時の切り分け

| 症状 | 原因の見込み | 対処 |
|------|--------------|------|
| A1. CI の `db` / `e2e` で `inbucket in supabase/config.toml is no longer supported` | `[inbucket]` が残っている | `grep -n inbucket supabase/config.toml` が空になるまで直す |
| A2. `db` の「Check generated types drift」が失敗 | `lib/database.types.ts` が 3.6.0 の出力と違う | ローカルで `npm run db:reset` → `npm run db:types` を、`npx supabase --version` が 3.6.0 の状態で行い、コミットする |
| A3. `check-migrations` が失敗 | プローブが `develop` の最新より前に並んでいる | 2.1 のリネーム手順 |
| B1. `deploy-db` の `db push --dry-run --remote` が失敗（認証・接続・証明書） | v3 の接続先の解決、または Supabase の CA 固定（v3.1 以降）の問題 | ログのエラー全文を確認する。`SUPABASE_ACCESS_TOKEN`、`SUPABASE_DB_PASSWORD`、`SUPABASE_PROJECT_ID` の Secret は変更していないので、まず Secret の期限切れを疑う。原因が分からなければ、ロールバック（6）を検討する |
| B2. `db push --yes --remote` が `HostedMutationConsentRequiredError` | `--yes` が付いていない | `ci.yml` の該当行に `--yes` と `--remote` が両方あることを確認する |
| B3. `db push` が「local stack」を対象にしたというログ | `--remote` が付いていない | `ci.yml` の該当行を直す。本番の `deploy-db` に進む前に必ず直す（staging で気づける） |
| B4. `db push` がプローブ以外のマイグレーションを適用しようとする | 環境の履歴とファイルが食い違っている | 適用する前に止める。`list_migrations` で環境の履歴と、`supabase/migrations/` の一覧を比べる |
| B5. `deploy-db` が `deploy-tip-check` で失敗 | 承認を待つ間にブランチが進んだ | `ci.yml` の説明のとおり、先頭の実行の `deploy-db` を再実行する |
| C1. 手動の `backup.yml` が `supabase db dump` で失敗（接続・証明書） | v3 の CA 固定とセッションプーラーの組み合わせ | ログの `Target:` の行（ホストとポートだけが出て、パスワードは出ない）を確認する。直らなければ、`backup.yml` の `version` だけを `2.120.0` に戻す PR を急いで出す。#276 以降の `dump-db.sh` は v2 に無い `--remote=<url>` を使うので、同じ PR で該当行を `--db-url "$DB_URL"` に戻す |
| C2. 手動の `backup.yml` が `check-dump.sh` で失敗 | v3 のダンプの形が変わった | `scripts/backup/check-dump.sh` の期待値を、v3 の出力に合わせて見直す。ロールのダンプで `GRANT SET ON PARAMETER "log_min_messages" ...` が無くなるのは想定内（復元には影響しない） |
| D1. ローカルで `supabase db push` がローカルに適用された | v3 では `--remote` が無いとローカルが対象 | 想定どおりの動き。ホスト側に適用したいときだけ `--remote` を付ける |

どの段階でも、本番のデータを変更するコマンドをこの手順書の外で実行しないでください。迷ったら、そこで止めて相談します。
