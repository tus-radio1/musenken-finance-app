# 運用手順（バックアップ・復元と監視）

本番のデータを失わないための手順と、異常に気付くための手順をまとめる。Issue #75 の成果物。

| ファイル | 内容 | 主な読者 |
| --- | --- | --- |
| [backup-restore.md](backup-restore.md) | バックアップの方針、外部サービスの準備、復元の手順、四半期の復元テスト、代替わりの引き継ぎ | 会計担当（鍵の保管と復元テスト）、システム担当（準備と復元作業） |
| [monitoring.md](monitoring.md) | Healthchecks.io・Sentry・Speed Insights の設定、領収書の日次清掃（`receipt-cleanup-daily`）の導入手順、通知が来たときの最初の対応 | システム担当。通知メールの宛先である会計担当も、最初の対応の節は読んでおく |

## 導入状況

この手順書は、仕組みを実装する PR より先に公開する（Issue #75 の PR1）。まだ存在しない仕組みには `（PR で導入予定）` と付けている。実装の PR が入るたびに、該当の印を外す。

| 仕組み | 状況 |
| --- | --- |
| バックアップ用のスクリプトと CI の確認 | 導入済み（`scripts/backup/`。CI の `db` ジョブで、秘密情報なしで毎回確認する） |
| 週次のバックアップ用ワークフロー | 稼働中（`.github/workflows/backup.yml`。毎週月曜 03:17（JST）に `main` で動く。`workflow_dispatch` で手動実行もできる）。2026-12-13 の手動実行と 2026-12-14 の定期実行が成功した |
| 領収書の日次清掃（Issue #183） | ワークフローは用意済み（`.github/workflows/receipt-cleanup.yml`。毎日 03:41（JST）に `main` で動く。既定は dry-run で、何も削除しない）。GitHub の Environment `receipt-cleanup`・secret・変数と Healthchecks のチェックは未作成。作成と dry-run → 適用の切り替えの手順は [monitoring.md](monitoring.md#6-receipt-cleanup-daily) |
| 年度切替の死活通知（マイグレーション） | 稼働中（`supabase/migrations/20261213100000_fiscal_year_rollover_heartbeat.sql`）。本番の Vault に URL を登録済みで、2026-12-14 00:00（JST）の ping が届いた |
| Sentry によるエラー監視 | 稼働中（本番の DSN を設定済み。ソースマップも Sentry にアップロードする）。確認用の画面は `/admin/monitoring` |
| Vercel Speed Insights による表示速度の計測 | コードは導入済み（Issue #79）。Vercel の画面で有効にするまでは計測されない |
| 復元テスト | 2026-12-14 に 1 回目を行い、DB と領収書を復元できた（結果は backup-restore.md の「四半期の復元テスト」の表） |

外部サービスの準備（backup-restore.md の準備手順 S1〜S9）は 2026-12-13 に済んでいる。

## 守ること

- 鍵・パスフレーズ・ping URL・DB パスワードの値を、Git・Issue・PR・チャットに書かない。この手順書にも書かない。
- 本番への書き込みを伴う手順（Vault の登録・削除など）は、実行前に会計担当とシステム担当で確認する。
- 外部サービスのアカウントは、すべて部の Gmail で作る。個人のアカウントで作らない。
