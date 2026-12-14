# CI/CD

## ワークフロー

| ファイル | 実行契機 | 内容 |
| --- | --- | --- |
| `.github/workflows/ci.yml` | `develop` / `main` 向け PR と push | `app` ジョブで lint、型検査、テスト、ビルドを実行し、`db` ジョブでローカル Supabase の reset、seed、lint を検証し、`e2e` ジョブで Playwright の E2E を実行します。push のときは、`app`・`db`・`e2e` がすべて成功した場合に限り、`db-changes`・`deploy-gate`・`deploy-db` が Supabase へマイグレーションを適用します（次節）。年度切替 cron も SQL マイグレーションで更新されます。 |
| `.github/workflows/backup.yml` | 毎週月曜 03:17（JST）の `schedule`（`main` のみ）と `workflow_dispatch` | 本番の DB と領収書を暗号化して B2 に複製します。詳細は下の「週次バックアップ」を参照してください。 |

`.github/workflows/deploy-db.yml` は廃止しました（Issue #73）。DB のデプロイは `ci.yml` の中で、CI の成功を待ってから実行します。

### DB デプロイ（`ci.yml` の push 実行）

`develop` / `main` への push では、`app`・`db`・`e2e` と並行して `db-changes` が動き、3 つがすべて成功した同じコミットでだけデプロイに進みます。1 つでも失敗または取り消しになると、`deploy-gate` と `deploy-db` はスキップされ、Supabase には何も適用されません。

| ジョブ | 役割 |
| --- | --- |
| `db-changes` | `scripts/ci/db-deploy-needed.sh` を実行します。同じ環境（staging / production）へ最後に成功したデプロイのコミットと現在のコミットを比べ、`supabase/migrations/` に差分があるときだけ `deploy=true` にします。`github.event.before` との差分は使いません。直前の push で CI が失敗してマイグレーションが未適用のまま残っていても、次に緑になった push が拾うためです。比較の基準にするのは、同じ環境名・同じブランチ（`ref`）で、このリポジトリの GitHub Actions（`performed_via_github_app.slug` が `github-actions`）が書いた記録だけです。deployments API の `environment` による絞り込みは大文字小文字を区別しないため、`production` で問い合わせると Vercel の連携が作った `Production` の記録（`ref` がコミット sha）も返ります。それを基準にすると、DB に適用していないのに「適用済み」と誤判定するので除外しています。作成者のログイン名では絞りません（人が実行することもあるため）。履歴が分からないときと、記録のコミットが見つからないときはデプロイする側に倒します。GitHub API がエラーを返したときはジョブを失敗させ、黙ってスキップはしません。 |
| `deploy-gate` | `scripts/ci/deploy-tip-check.sh` で、この実行がデプロイしてよいか確認します。実行中のコミットがブランチの先頭ならデプロイします。先頭が進んでいる場合は、新しいコミットが `supabase/migrations/` を変えていなければ（compare API で `ahead` かつ migrations に差分なし）、この実行がデプロイします。Dependabot の自動マージ（`github-actions[bot]` のコミット）や `[skip ci]` のコミットには push の CI が走らず、「新しい実行がデプロイする」が成り立たないためです。新しいコミットがマイグレーションを変えている場合と、履歴が分岐している場合は、新しい実行がデプロイを引き受けるので、この実行は進みません。CI の完了順とコミット順は一致しないため、遅れて終わった古い実行が、待機中の新しいデプロイを置き換えるのも防ぎます。API がエラーを返したときはジョブを失敗させ、黙ってスキップも黙ってデプロイもしません。 |
| `deploy-db` | `staging`（`develop`）または `production`（`main`）の Environment で、`supabase link` → `db push --dry-run --remote` → `db push --yes --remote` を実行します。承認を待っている間にブランチが進んだ場合に備え、実行の直前に `deploy-gate` と同じ判定をもう一度行います。デプロイしてはいけない状態（先頭が進み、その間にマイグレーションが変わっている、など）なら成功扱いにせず失敗させます。成功扱いにすると、適用していないコミットのデプロイ記録が残り、後の判定を誤らせるためです。 |

- **本番の承認**: `production` Environment の required reviewers による承認は従来どおり必要です。承認依頼は「Deploy Supabase」ではなく、**CI の実行にある `deploy-db` ジョブ**に出ます。`main` へのマージから CI（約 10 分）が終わるまで、承認依頼は出ません。マイグレーションを含まないリリースでは `deploy-db` がスキップされ、承認依頼も出ません。
- **手動実行は廃止**: `workflow_dispatch` はありません。失敗したデプロイを再試行するときは、その CI の実行で `deploy-db` ジョブを再実行します（Re-run jobs。緑だった同じコミットを再度デプロイします）。再実行できるのは実行から 30 日以内です。それを過ぎたら、`develop` / `main` への新しい緑の push（例: 空コミットの PR）で、未適用のマイグレーションがまとめて適用されます。赤いコミットを手動でデプロイする経路はありません。
- **古い実行の再実行**: 先頭が進んだあとに古い実行の `deploy-db` を再実行すると、`deploy-db` の最初の確認ステップ（`deploy-tip-check.sh --require`）で失敗します。新しいコミットがマイグレーションを変えている場合が該当し、`db push` までは進みません。新しいコミットがマイグレーションを変えていなければ、この確認は通り、そのまま `db push` まで進みます（既に適用済みの版は `db push` が飛ばします）。どちらもデータには影響しません。マイグレーションが変わった場合は、先頭の実行の `deploy-db` を再実行します。
- **`deploy-db` 以外のジョブは `staging` / `production` の Environment を使わないでください**: `db-changes` が `deploy=false` と判定してよいのは、その環境・ブランチの `github-actions` の成功記録がすべて `deploy-db` によって書かれているときだけです。ほかのジョブ（や別のワークフロー）が同じ Environment で成功の記録を作ると、DB に適用していないコミットが「適用済み」とみなされ、デプロイが黙ってスキップされます。`ci.yml` の `deploy-db` にも同じ注意をコメントで書いています。
- **`supabase/config.toml` は対象外**: `db push` はマイグレーションだけを適用し、ホスト側の Auth・API・Storage の設定は同期しません。以前のパスフィルタは `config.toml` の変更でも起動していましたが、実質的には何も適用していませんでした。ホスト側の設定は、これまでどおり手動でレビューして変更します。
- **同時実行**: PR の CI は同じ ref の古い実行を取り消します。`develop` / `main` への push の CI は実行ごとに別グループにし、デプロイを含む実行を取り消しません。そのため、すべての push で CI が全部走ります。デプロイジョブ自体も環境ごとの同時実行グループで直列化し、取り消しません。
- **Vercel は待ちません**: フロントエンドの Vercel デプロイは push 直後に始まり、CI の完了を待ちません。そのため、staging の DB の反映はフロントエンドより約 10 分遅れます。DB が先に必要な変更（DB 先行のリリース）では、CI の `deploy-db` の成功を確認してから、それに依存するコードの PR をマージします。

### バックアップスクリプトの確認（`db` ジョブ）

`db` ジョブの最後で、バックアップ用のスクリプト（`scripts/backup/`、Issue #75）を、秘密情報なしで動かして確認します。

| ステップ | 内容 |
| --- | --- |
| `Backup scripts unit tests` / `Install backup tools` / `Backup smoke test` | 単体テスト（`test-run-quiet.sh`、`test-check-dump.sh`）のあと、`install-tools.sh` で `age` と、SHA256 を固定した `rclone` を入れます。`smoke-test.sh` は、その場で作った一時的な `age` 鍵と、ローカル Supabase のデモ用 S3 キーだけを使います。`dump-db.sh` で DB を暗号化して取り出し、復号して `check-dump.sh` を通す往復を確認します。続いて `copy-receipts.sh` で、ローカルの `receipts` を、暗号化した別ディレクトリへ複製します。ページをまたぐ一覧、バイト単位の一致、2 回目に何も転送しないこと、元のファイルを消しても複製が残ることを確認します。失敗する場合は、公開ログにオブジェクト名が出ないことも確認します。外部サービスにはつながず、本番の鍵も使いません。 |

このステップが壊れると、`db` が赤くなり、`deploy-db` も止まります。原因がスクリプトなら修正し、一時的な外部要因（ダウンロード失敗など）なら再実行してください。

### 週次バックアップ（`backup.yml`）

`.github/workflows/backup.yml` は、本番の DB と `receipts` バケットを暗号化して Backblaze B2 に複製します（Issue #75）。実際の処理は `scripts/backup/` のスクリプトが行い、ワークフローは順番に呼び出すだけです。手順と復元は [../operations/backup-restore.md](../operations/backup-restore.md) にあります。

| 項目 | 内容 |
| --- | --- |
| 実行契機 | 毎週日曜 18:17（UTC）、つまり月曜 03:17（JST）の `schedule` と、手動の `workflow_dispatch`。`pull_request` と `push` では動かないため、PR の CI には影響しません。ジョブには `github.ref == 'refs/heads/main'` の条件があり、`main` 以外では実行されません。 |
| 権限と同時実行 | `permissions` は `contents: read` のみ。`concurrency` のグループは `backup` で、実行中のものは取り消しません。ジョブのタイムアウトは 60 分です。 |
| Environment | `backup`。Deployment branches は `main` のみで、Required reviewers は付けません（無人で動かすため）。`deployment: false` を指定しているので、デプロイの記録は作られません。secret と variable の一覧は [backup-restore.md](../operations/backup-restore.md) の S4 にあります。 |
| 実行の流れ | 事前確認（空の secret・variable があれば、名前だけを挙げて失敗する）→ Healthchecks に `/start` → チェックアウト（`persist-credentials: false`）→ ツールの導入 → DB の dump と暗号化 → 領収書の複製と暗号化した一覧の作成 → 手元で `sha256sum -c` を確認 → 実行ディレクトリを B2 の `db/<日付>-<run_id>-<run_attempt>/` にアップロード → アップロード後に `rclone check --one-way` で内容を照合 → 最後に `COMPLETE` を置く → 成功を ping。いずれかが失敗したら、最後のステップが `/fail` を ping します。 |
| 再実行 | 実行ごとに別のディレクトリ名（`run_attempt` を含む）を使うため、再実行が途中までのアップロードとぶつかりません。復元に使えるのは、`COMPLETE` があり、`sha256sum -c` が通るディレクトリだけです。 |
| 秘密情報の扱い | secret は、必要なステップの `env:` でだけ渡し、`run:` の中に `${{ secrets.* }}` を書きません。ping の URL は表示しません。外部コマンドの出力はスクリプトが非公開のファイルに退避し、公開ログには固定のメッセージと件数だけを出します。アーティファクトはアップロードしません。 |
| 第三者の Action | このジョブは本番 DB の接続情報を持つため、`actions/checkout` と `supabase/setup-cli` はコミット SHA で固定しています。更新するときは、SHA とコメントのバージョンを一緒に変えます。 |

`backup` Environment は、`ci.yml` の `deploy-db` が使う `staging` / `production` とは別物です。`deploy-db` だけが `staging` と `production` の Environment を使う、という決まり（`ci.yml` の INVARIANT）は変わりません。`scripts/ci/db-deploy-needed.sh` は、この 2 つの Environment のデプロイ記録を「`deploy-db` が書いたもの」とみなして判定するので、`backup.yml` を含む他のジョブやワークフローでは、`environment: staging` や `environment: production` を使わないでください。

初回は、secret・variable を設定し終えてから、`main` で Actions の Backup を `Run workflow` で 1 回動かして確認します。失敗したときは、失敗したステップ名と、ログに出る `[upload run directory] failed (exit N)` のようなラベルから原因を探します（ログに値は出ません）。ワークフローを止めたいときは、Actions の画面で無効にするか、このファイルを戻します。すでに書き込まれたバックアップは、CI のキーでは削除できないので影響を受けません。

### CI の安定化策

`db` と `e2e` は、どちらも CI 上で `scripts/ci/supabase-start.sh` を使ってローカル Supabase を起動します。直接 `supabase start` は呼びません。

- 起動前に、Supabase のポート `54320-54329` を OS のエフェメラルポート（一時的に割り当てられるポート）から除外します（`net.ipv4.ip_local_reserved_ports`）。イメージ取得中の送信接続が 54322 を先に使ってしまう競合を避けるためです。
- それでも起動に失敗したときは、`supabase stop --no-backup` で片付けて最大 3 回まで試行します。失敗のたびに `ss` でポートの使用者をログに出します。
- `e2e` ジョブの `npx playwright install --with-deps chromium` は、apt の一時的な失敗に備えて 15 秒待ってから 1 回だけ再試行します。
- Playwright は CI で `retries: 1` のため、1 回目に失敗して再試行で通ったテスト（flaky）は緑で終わります。`scripts/ci/playwright-flaky-summary.sh` が JSON レポートから件数を数え、ジョブのサマリーに表と対象テスト名を出し、1 件以上あれば警告を出します。ジョブは失敗させません。

| ブランチ | Supabase 環境 |
| --- | --- |
| `develop` | staging |
| `main` | production |

## マイグレーションの流れ

1. `npx supabase migration new <name>` で新規マイグレーションを作成します。
2. `npm run db:reset` でローカルのマイグレーションと seed を検証します。
3. PR を作成し、CI の `app`・`db`・`e2e` を通します。`db` ジョブはマイグレーションの順序と不変性も検査します（下記）。
4. `develop` へマージすると、その push の CI（`app`・`db`・`e2e`）が全部成功したあとに、マイグレーションがあれば staging へ自動デプロイされます。
5. `develop` から `main` へ PR を作成し、レビュー後にマージします。
6. `main` へのマージ後、CI が全部成功し、マイグレーションがあれば、CI の実行の `deploy-db` ジョブに `production` Environment の承認依頼が出ます。required reviewers が承認すると production にデプロイされます。

### マイグレーションの順序と不変性の検査

`db` ジョブは、PR のときだけ `scripts/ci/check-migrations.sh` で次を検査し、1 つでも違反すると失敗します。`supabase db push` はリモートの最後のマイグレーションより前に並ぶ新規ファイルを拒否し、適用済みのバージョンを書き換えても何もせず成功するためです。

- 追加したファイルは `<14 桁のバージョン>_<名前>.sql` の形式であること。
- 追加したファイルのバージョンが、ベースブランチ（`origin/<base>`）にある最新のバージョンより大きいこと。ほかの PR が先にマージされて順序が前後した場合は、バージョンを付け直します。
- ベースブランチに既にあるマイグレーションを変更・改名・削除していないこと。直す場合は新しいファイルを追加します。
- 同じバージョンのファイルが 2 つ以上ないこと。

`strict_required_status_checks_policy` が `false` のため、CI のあとにベースブランチが進むことがあります。この検査は有効な防御ですが、完全な保証ではありません。複数の PR を並行して進めるときは、マージ前に最新のベースと比べてバージョンの順序を確認してください。

### hotfix のマイグレーションを `main` に先に入れた場合

`main` へ直接 hotfix のマイグレーションを入れると、`develop` にはまだ無いため、次のリリース PR（`develop` → `main`）や `main` から `develop` へのバックマージで、`develop` 側のマイグレーションが `main` の最新より前に並びます。`db` ジョブの検査はこれを失敗にします（`db push` が拒否するのと同じ条件です）。次のどちらかで直します。

1. リリース PR（`develop` → `main`）で止まった場合: `develop` 側の、まだ本番に適用されていないマイグレーションのバージョンを、`main` の最新より後に付け直します。staging に適用済みのものは、付け直すと別の版として二重に適用されるため、先に staging の状態を確認します。適用済みのファイルは変更しません。
2. `main` の hotfix を `develop` へ取り込む PR で止まった場合: hotfix のファイルは本番に適用済みで変更できません。`develop` に既に新しいマイグレーションがあるなら、staging にはこの hotfix が無いので、`supabase db push --include-all --remote` で順序の合わないファイルを適用する必要があります。適用順が環境ごとにずれるため、影響を確認したうえで慎重に使います。CI の `deploy-db` はこのオプションを使いません。

いずれも、`develop` へマージして staging に適用する前に判断してください。

検査スクリプトのテストは `scripts/ci/test-check-migrations.sh`、デプロイ判定スクリプトのテストは `scripts/ci/test-db-deploy-needed.sh`、先頭確認スクリプトのテストは `scripts/ci/test-deploy-tip-check.sh` で実行できます（いずれも一時ディレクトリだけを使います。後の 2 つは `jq` が無いときは Docker の jq を使います）。

Vercel のフロントエンド配信と Supabase の DB 配信はアトミックではありません。マイグレーションは expand/contract を守り、古いフロントエンドでも安全に動作する後方互換な変更にします。適用済みマイグレーションは編集せず、必ず新しいファイルを追加します。

`lib/database.types.ts` は現在リモートプロジェクトから生成された型で、ローカルのマイグレーションから生成した型と次の差分があります（2026-10-08 時点で確認）。

- `transactions.transaction_kind`: コミット済みの型では enum `transaction_kind`、マイグレーションでは `TEXT` + CHECK 制約
- `transactions.financial_account_id` の外部キー（`transactions_financial_account_id_fkey`）がコミット済みの型に無い
- RPC 引数の nullability、`ComputedFields`、`__InternalSupabase` など CLI バージョン由来の差分

そのため CI の型ドリフト検査は `continue-on-error: true`（情報表示のみ）にしています。本番スキーマとマイグレーションの間にずれが無いか確認したうえで `npm run db:types` で再生成し、型検査が通ることを確認してから CI の許容設定を外します。
