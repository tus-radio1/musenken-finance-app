# CI/CD

## ワークフロー

| ファイル | 実行契機 | 内容 |
| --- | --- | --- |
| `.github/workflows/ci.yml` | `develop` / `main` 向け PR と push | `app` ジョブで lint、型検査、テスト、ビルドを実行し、`db` ジョブでローカル Supabase の reset、seed、lint を検証し、`e2e` ジョブで Playwright の E2E を実行します。 |
| `.github/workflows/deploy-db.yml` | 対象ブランチへの push で Supabase 関連ファイルが変化した場合、または手動実行 | マイグレーションを適用します。年度切替 cron も SQL マイグレーションで更新されます。 |

### CI の安定化策

`db` と `e2e` は、どちらも CI 上で `scripts/ci/supabase-start.sh` を使ってローカル Supabase を起動します。直接 `supabase start` は呼びません。

- 起動前に、Supabase のポート `54320-54329` を OS のエフェメラルポート（一時的に割り当てられるポート）から除外します（`net.ipv4.ip_local_reserved_ports`）。イメージ取得中の送信接続が 54322 を先に使ってしまう競合を避けるためです。
- それでも起動に失敗したときは、`supabase stop --no-backup` で片付けて最大 3 回まで再試行します。失敗のたびに `ss` でポートの使用者をログに出します。
- `e2e` ジョブの `npx playwright install --with-deps chromium` は、apt の一時的な失敗に備えて 15 秒待ってから 1 回だけ再試行します。
- Playwright は CI で `retries: 1` のため、1 回目に失敗して再試行で通ったテスト（flaky）は緑で終わります。`scripts/ci/playwright-flaky-summary.sh` が JSON レポートから件数を数え、ジョブのサマリーに表と対象テスト名を出し、1 件以上あれば警告を出します。ジョブは失敗させません。

| ブランチ | Supabase 環境 |
| --- | --- |
| `develop` | staging |
| `main` | production |

## マイグレーションの流れ

1. `npx supabase migration new <name>` で新規マイグレーションを作成します。
2. `npm run db:reset` でローカルのマイグレーションと seed を検証します。
3. PR を作成し、CI の `app` と `db` を通します。
4. `develop` へマージすると staging に自動デプロイされます。
5. `develop` から `main` へ PR を作成し、レビュー後にマージします。
6. `main` へのマージ後、`production` Environment の required reviewers が承認すると production にデプロイされます。

Vercel のフロントエンド配信と Supabase の DB 配信はアトミックではありません。マイグレーションは expand/contract を守り、古いフロントエンドでも安全に動作する後方互換な変更にします。適用済みマイグレーションは編集せず、必ず新しいファイルを追加します。

`lib/database.types.ts` は現在リモートプロジェクトから生成された型で、ローカルのマイグレーションから生成した型と次の差分があります（2026-10-08 時点で確認）。

- `transactions.transaction_kind`: コミット済みの型では enum `transaction_kind`、マイグレーションでは `TEXT` + CHECK 制約
- `transactions.financial_account_id` の外部キー（`transactions_financial_account_id_fkey`）がコミット済みの型に無い
- RPC 引数の nullability、`ComputedFields`、`__InternalSupabase` など CLI バージョン由来の差分

そのため CI の型ドリフト検査は `continue-on-error: true`（情報表示のみ）にしています。本番スキーマとマイグレーションの間にずれが無いか確認したうえで `npm run db:types` で再生成し、型検査が通ることを確認してから CI の許容設定を外します。
