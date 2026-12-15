# 実装状況インベントリ（初回調査 2026-10-22 / 閲覧方針を 2026-12-05 更新 / Issue・旧画面を 2026-12-15 更新）

このドキュメントは、TODO リストを作るための現状把握用です。記載内容はすべて、リポジトリ内のファイルと、この調査で実行したコマンド（`git log`、`gh issue list`、`gh pr list`、`grep` など）の結果にもとづいています。テストや CI、UI デザイン、パフォーマンスの監査は対象外です。

要件定義の本体は `.claude/docs/DESIGN.md` です。機能仕様の原本はローカル専用の `docs/specification.md`（`.gitignore` の 45〜49 行目により `docs/manual/` 以外の `docs/` は Git 管理外）にあります。

現在の行・部員・添付書類の閲覧範囲は、後から追加された [データの閲覧範囲](../security/visibility-policy.md) を参照してください。この追跡対象の方針は、Tier 7 に関するローカル専用 specification / beta 文書の古い説明より優先します。

## 概要とスタック

| 項目 | 内容 | 根拠 |
| --- | --- | --- |
| フレームワーク | Next.js `16.0.10`（App Router、Server Actions）、React `19.2.0`、TypeScript | `package.json` |
| UI | Tailwind CSS v4、Radix UI / shadcn/ui（`components/ui/`）、lucide-react、sonner（トースト）、recharts、next-themes | `package.json`、`components.json` |
| フォーム | react-hook-form + zod（`lib/schema.ts`、`lib/validations.ts`） | `package.json` |
| データ取得 | Server Components + Server Actions、サイドバーのみ SWR（`lib/use-sidebar-data.ts`） | |
| DB / 認証 / ストレージ | Supabase（Postgres + RLS、Supabase Auth、Storage バケット `receipts`）。`@supabase/ssr` でクッキーセッションを扱う | `utils/supabase/*.ts`、`proxy.ts` |
| 認証ガード | `proxy.ts`（Next.js 16 の middleware 相当）で未ログイン時に `/login` へリダイレクト | `proxy.ts:146-148` |
| ログイン方式 | 学籍番号 + パスワード | `app/login/actions.ts:16` |
| 年度切替 cron | 毎日 0:00 JST に `pg_cron` が `private.run_fiscal_year_rollover()` を直接実行し、結果を Healthchecks.io に送る（本番の Vault に URL がある場合のみ） | `supabase/migrations/20261204170000_close_fiscal_year_and_password_audit_gaps.sql`、`supabase/migrations/20261213100000_fiscal_year_rollover_heartbeat.sql` |
| ホスティング | フロントエンドは Vercel の Git 連携、DB は GitHub Actions からデプロイ | `README.md`、`docs/manual/dev-environment/ci-cd.md` |
| パッケージ管理 | npm（`package-lock.json`）。Node.js 22 | `README.md` |
| テスト | Vitest（`tests/lib/*.test.ts`、`lib/` の純粋関数のみ） | `vitest.config.mts` |

### ディレクトリ構成

```
app/
  (authenticated)/      ログイン後の画面（layout.tsx でサイドバー等を描画）
    page.tsx            ホーム
    applications/       経費申請
    subsidies/          支援金申請（manage/ は支援金管理）
    ledger/             出納帳（班別・部全体）
    members/            部員情報（manage/ は部員管理）
    budget/             予算管理
    cash-box/           金庫の枚数
    settings/           設定
    admin/              財布の管理（financial-accounts/）、エラー通知の確認（monitoring/）。users/page.tsx は廃止済みで notFound
  actions.ts            取引系 Server Actions。領収書は receipt-upload-actions.ts で署名 URL を発行・確認
  login/                ログイン
components/             画面部品（transaction/、subsidy/、ledger/、ui/）
lib/                    認可（auth/、roles/）、スキーマ、集計ロジック、画像圧縮など
utils/supabase/         Supabase クライアント生成
supabase/               config.toml、migrations/（27 本）、seed.sql、functions/
tests/lib/              Vitest のユニットテスト
docs/manual/            日本語マニュアル（Git 管理対象）
```

## 機能一覧と完成度

状態の凡例: **完了** = 仕様の主要項目が UI とサーバーの両方で動く / **一部** = 一部の仕様が未実装または仕様と食い違う / **未接続** = サーバー側だけあって UI から到達できない / **廃止** = 意図的に無効化。

| 機能 | 主なファイル | 状態 | 備考 |
| --- | --- | --- | --- |
| ログイン / ログアウト | `app/login/page.tsx`、`app/login/actions.ts`、`app/actions.ts:65`（`signOut`） | 完了 | 学籍番号でログイン。`lib/rate-limit.ts` にログイン用のレート制限あり |
| ホーム（直近 5 件・今年度集計） | `app/(authenticated)/page.tsx`、`components/dashboard-stats.tsx`、`components/recent-applications.tsx` | 完了 | 経費と支援金を合算して集計（`page.tsx:112-120`） |
| 経費申請 一覧・新規・編集・削除 | `app/(authenticated)/applications/page.tsx`、`components/applications-table.tsx`、`components/transaction-form.tsx`、`components/transaction-row-actions.tsx`、`app/actions.ts` | 一部 | 検索・フィルタ・ソートあり。仕様では「削除は admin のみ」だが、実装は作成者本人が `pending` のものを削除できる（`app/actions.ts:9`、RLS `transactions_delete_own_pending`）。仕様側の更新漏れの可能性あり |
| 経費の承認 / 却下 | `components/approval-actions.tsx`、`app/actions.ts:293`（`updateTransactionStatus`） | 完了 | 通常取引の承認者は admin と会計。班長は承認できず、本人の申請も承認不可 |
| 領収書アップロード（経費） | `components/transaction/receipt-upload.tsx`、`lib/image.ts`、`app/actions.ts:73` | 一部 | 詳細は後述。ボタンでファイルを選ぶ方式のみで、D&D はない |
| 支援金申請 一覧・新規・編集・削除 | `app/(authenticated)/subsidies/page.tsx`、`components/subsidy-form.tsx`、`components/subsidy-items-table.tsx`、`components/subsidy/items-edit-dialog.tsx`、`app/(authenticated)/subsidies/actions.ts` | 一部 | 新規申請時は「根拠書類」（見積書等）のアップロードが必須。仕様 C3 の「領収書（必須）」とは異なり、領収書は承認後に提出する流れ（`subsidies/actions.ts:9`）。実装が新しく、仕様書が古い可能性が高い |
| 支援金状態変更 RPC（#90・PR2） | `set_subsidy_status`、`app/(authenticated)/subsidies/manage/*`、`lib/subsidy-status.ts` | 完了 | dry-run・確認・理由・版数による競合検出・二重監査ログを実装。会計は現年度のみ、admin は過年度も理由付きで変更可能。PR2c は Data API からの直接状態更新・pending 以外での新規登録を拒否。linked 項目は同状態の no-op 以外は不可。取引は変更・削除しない。機能フラグ `subsidy_linked_ledger_enabled` は `false` のまま。購入・入金連携は PR5〜PR7 の対象 |
| 支援金管理（申請・詳細編集・論理削除） | `app/(authenticated)/subsidies/manage/*` | 完了 | admin / 会計のみ（`subsidies/manage/actions.ts`）。会計は過年度を読み取り専用。算定額・実経費額の既存編集は継続（PR2 Q4） |
| 出納帳（班別） | `app/(authenticated)/ledger/page.tsx`、`app/(authenticated)/ledger/actions.ts`、`components/ledger-view.tsx`、`components/ledger/*`、`lib/ledger.ts` | 完了 | 支援金を仮想行として統合。PR4（#90）から従来方式（仮想行）と紐づけ方式の両方に対応し、紐づけた取引には「支援金: 品名」のバッジを付ける（機能フラグはオフで、現在は従来方式だけ）。「未執行」の申請項目は実経費額が 0 より大きいときだけ班の支出として 1 行計上する（`lib/ledger-subsidy.ts`）。グループ閲覧制限はサーバー側で判定（`ledger/actions.ts:64-76`）。Realtime 購読あり（`components/ledger-view.tsx:212-227`） |
| 部全体会計・財布別残高 | `supabase/migrations/20260612120000_add_club_wide_ledger.sql`、`supabase/migrations/20261210120000_issue67_wallet_balances.sql`（RPC `get_wallet_balances`）、`components/ledger/club-ledger-summary.tsx`、`lib/ledger-data.ts`（`readWalletBalances`）、`lib/roles/permissions.ts`（`canViewClubLedger`） | 一部 | 閲覧・集計・財布フィルタは実装済み。財布別残高（#67）は全会計グループ・全年度の承認以降の取引（受付中・却下・削除済みを除き、資金移動は含む）を、選択年度の末日まで累計した額。停止中でも残高のある財布は「（停止中）」付きで表示し、合計残高に含める。期首残高は会計が部全体会計の収入「繰越」として登録する（専用機能なし。手順は `docs/manual/business-flows/flows.md` の「財布別残高」）。財布マスタ（`financial_accounts`）の管理画面は #81 で追加済み（下の「財布の管理（#81）」行） |
| 取引財布の選択・訂正（#94） | `app/actions.ts`、`components/transaction-form.tsx`、`components/approval-actions.tsx`、`supabase/migrations/20261206140000_issue94_wallet_selection.sql` | 完了 | 会計・管理者が登録・編集・承認時に有効な財布を選択。申請者編集では既存値を保持し、無効財布は新規割当・承認に使えない。#94 より前に「金庫」で記録した口座の取引は、残高（#67）を実残高と合わせるため会計・管理者が財布を訂正する。財布マスタの管理画面は #81 で追加済み（下の「財布の管理（#81）」行） |
| 財布の管理（#81） | `app/(authenticated)/admin/financial-accounts/*`、`lib/financial-accounts.ts`、`supabase/migrations/20261223100000_issue81_wallet_management.sql`（トリガー `guard_financial_accounts_write`）、`lib/roles/permissions.ts`（`canManageFinancialAccounts`） | 完了 | 管理者のみ（画面・Server Action・RLS）。財布の一覧（名前・種別・有効/停止中・現在の残高・既定の金庫）、追加（名前と種別）、名前の変更、停止、再開ができる。物理削除、追加後の種別変更、並び順の変更はできない。新しい財布は並び順の最後に入るため、既定の金庫（有効な金庫のうち並び順が先頭のもの。申請者の経費が記録される財布）は追加では変わらない。停止は、有効な金庫が 1 つもなくなる場合と、残高が 0 円でない場合（`get_wallet_balances` と同じ定義の累計。受付中の取引は数えない）に拒否される。これらのルールは画面だけでなく DB のトリガーでも強制する（API 経由の `authenticated` / `anon` が対象で、SQL エディタなどの運営用の経路は対象外）。名前は前後の空白なしの 1〜50 文字で、停止中のものを含めて重複できない。追加・名前の変更・停止・再開はすべて変更履歴に「財布」として残り、概要に「停止」「再開」「名前の変更: 旧 → 新」と表示する |
| 資金移動（金庫 ⇔ 銀行） | `components/transfer-form.tsx`、`components/ledger-view.tsx`、RPC `create_transfer` | 完了 | 2026-10-25：部全体出納帳に会計・admin のみ表示。両行を作成時に承認し、承認者・承認日時・登録履歴を一括保存。片側の編集・削除は不可 |
| 部員情報 | `app/(authenticated)/members/page.tsx`、`components/members-table.tsx` | 完了 | |
| 部員管理（追加・編集・退部・削除・PW リセット） | `app/(authenticated)/members/manage/*` | 完了 | 会計・部長・副部長・admin。追加時に「仮部員」ロールを自動付与（`members/manage/actions.ts:111`） |
| 予算管理（年度予算・グループ追加・有効/無効・年度データ削除） | `app/(authenticated)/budget/*` | 完了 | 繰入金・収入（carryover）にも対応（`20260426130000_add_carryover_and_income.sql`） |
| 金庫の枚数（#267） | `app/(authenticated)/cash-box/*`、`lib/cash-count.ts`、`supabase/migrations/20261220100000_issue267_cash_counts.sql`（テーブル `cash_counts`、RPC `get_cash_balances_as_of`） | 完了 | 会計・admin のみ閲覧・登録・編集・削除できる（画面・Server Action・RLS で制限）。数えた日ごとに 1 件の記録を残し、日本円は紙幣 4 種・硬貨 6 種の枚数を入力する。外貨は通貨（`lib/cash-count.ts` の `CASH_CURRENCIES`）・額面・枚数を行ごとに入力し、通貨別に合計する（日本円の合計には含めない）。日本円の合計と、数えた日時点の台帳上の金庫残高（種別 `cash` の財布で、日付がその日以前の承認以降の取引を合計）の差額を表示する。登録・更新・削除は変更履歴に「金庫の枚数」として残る |
| 会計年度の自動切替 | `private.rollover_fiscal_year()` | 完了 | `pg_cron` から SQL を直接実行（`private.run_fiscal_year_rollover()` が内部で呼ぶ）。今日を含む年度がなければ Healthchecks に `/fail` が送られるため、年度を事前作成する |
| 設定（パスワード変更・テーマ） | `app/(authenticated)/settings/*` | 完了 | |
| 監査ログ | DB 行トリガー `private.audit_row_change()`、`lib/audit-log-display.ts`、`app/(authenticated)/audit-logs/page.tsx` | 完了 | 会計・admin 向け。支援金 RPC 操作は状態遷移・理由・区分を表示し、内部 `_rpc` メタデータを重複した差分項目として表示しない。管理者が自分の取引の承認内容を変えた履歴（`break_glass` マーカー、#72）は「確認対象」で絞り込め、強調表示される |
| 旧 admin 画面 | （削除済み） | 廃止 | `admin/actions.ts`・`admin/create-user.ts` は 2026-10-24 に、`notFound()` を返すだけだった `admin/users/page.tsx` は #82 で削除した。`/admin/users` は存在しないルートとして 404 になる。`app/(authenticated)/admin/` には今、財布の管理（`financial-accounts`）と監視（`monitoring`）がある |
| Tier 7（仮部員・OB/OG）のアクセス制限 | `lib/roles/permissions.ts`、`supabase/migrations/20261204180000_enforce_read_visibility.sql` | 完了 | `仮部員`・`OB`・`OG`・`OB・OG` は他ロールより優先。共有台帳・部員情報・他人の申請は閲覧不可。自分の既存申請と領収書は閲覧のみで、新規申請や編集は不可。詳細は[閲覧方針](../security/visibility-policy.md) |

## データモデルと権限

### テーブル・型・関数

マイグレーションは `supabase/migrations/` に 27 本（初期スキーマ `00000000000000_initial_schema.sql` から `20261008120000_ensure_receipts_bucket.sql` まで）。

- テーブル: `profiles`、`roles`、`user_roles`、`accounting_groups`、`fiscal_years`、`budgets`、`transactions`、`subsidy_items`、`subsidy_item_links`（支援金と取引の紐づけ、#90・PR4）、`audit_logs`、`system_config`、`financial_accounts`
- ビュー: `v_ledger_transactions`（`20260327130000_add_ledger_view.sql`、部全体会計マイグレーションで再定義）
- ENUM: `approval_status`（`pending` / `accepted` / `approved` / `rejected` / `receipt_received` / `refunded` / `received`）、`subsidy_status`（初期 6 値に `application_rejected` / `unexecuted` / `accounting_received` / `application_in_progress` などを追加）、`subsidy_category`、`subsidy_expense_type`、`income_type`
- 関数: `is_admin()`、`has_role()`、`is_accounting_or_admin()`、`is_club_group()`、`get_budget_usage()`、`create_transfer()`、`set_subsidy_status()`。`set_subsidy_status()` は状態・版数を照合し、変更の dry-run、権限・年度・遷移検証、操作監査を一つの DB 処理で行います。`get_budget_usage()` は従来方式の申請項目を仮想行（「未執行」は実経費額が 0 より大きいときの支出だけ）として、紐づけ方式の申請項目は実際の取引として 1 回ずつ数えます。紐づけた入金は「受領済み」（`received`）になるまで収入に含めません（`20261208110000_subsidy_pr4_budget_usage_dual_mode.sql`）
- `subsidy_items.version` は実質的な行更新ごとに DB が 1 増やします。状態遷移はこの版数と現在状態の両方が一致するときだけ実行されます。
- 論理削除: `transactions` / `subsidy_items` などに `deleted_at`（`20260320100000_add_soft_delete_columns.sql`）
- 型定義: `lib/database.types.ts`（`npm run db:types` で生成）

### RLS

全 11 テーブルで RLS が有効です。主なポリシーは `20260320100100_add_rls_policies.sql` と `20260612120000_add_club_wide_ledger.sql` にあります。

- `transactions` の SELECT は、読める班の一覧を返す `readable_group_ids()`（`can_read_group()` と同じ判定を全班にまとめて行う関数。1 文につき 1 回だけ評価されます、#252）で班種別・現在のロール・役員権限を確認します。一般部員は `general` / 種別未設定の班、制限付き班は所属者と役員、部全体班は admin・会計・部長・副部長が閲覧できます。本人の論理削除されていない申請は、現在の班権限がなくても読めます。
- `subsidy_items` の SELECT は申請者本人、取引を読める班の利用者、admin・会計に限ります。全ステータス・全カラムが対象で、申請理由や根拠書類の列を別投影にはしていません。
- `profiles` と `user_roles` は Tier 1〜6 の全員に読み取り可能です。部員ディレクトリに学籍番号を含めることを意図した方針です。Tier 7 は本人の行と自身に割り当てられたロール定義だけを読めます。
- `get_budget_usage()` は閲覧可能な班だけを返し、Tier 7・初回パスワード変更中の利用者を拒否します。集計規則は上の「関数」を参照。`subsidy_item_links` は、紐づいた取引か申請項目を読める利用者だけが閲覧でき、Data API からの書き込みはどのロールにも許しません。`v_ledger_transactions` は引き続き `security_invoker = on` です。
- 書き込みの多くは `createAdminClient()`（service role）経由で RLS をバイパスし、権限判定は Server Action 側の `resolveAuthWithRoles()` と `lib/auth/permissions.ts` が担います。

### ロールと権限

- ロール種別: `admin` / `accounting` / `leader` / `general`（`lib/roles/constants.ts`）
- 日本語ロール名: 会計・部長・副部長・仮部員・OB・OG・OB・OG（同上。Tier 7 は仮部員・OB・OG・OB・OG のいずれかの完全一致で判定）
- 判定ロジック: `lib/roles/access.ts`（`isAdmin`、`hasAccountingRole`、`canManageMembers`、グループ別ロール）
- ナビ表示: Tier 7 には出納帳・部員情報・管理・新規申請へのリンクを表示しません。Tier 7 のアクセス制限はクライアントの表示だけでなく、ページ・Server Action・RLS でも確認します。
- ページ側の権限チェック: `/budget`（`budget/page.tsx:119`）、`/members/manage`、`/subsidies/manage`（`readAllSubsidies` 内）はサーバー側で拒否します。

## 環境とデプロイ

| 環境 | DB | フロントエンド | 手順書 |
| --- | --- | --- | --- |
| ローカル | Docker 上の Supabase（`npm run db:start` / `db:reset` で migrations と `seed.sql` を適用） | `npm run dev` | `docs/manual/dev-environment/local-setup.md` |
| staging | `develop` への push の CI（`app`・`db`・`e2e`）が成功したあと、`ci.yml` の `deploy-db` ジョブがマイグレーションを適用 | Vercel Preview | `docs/manual/dev-environment/staging-setup.md` |
| production | `main` への push の CI が成功したあと、CI の実行の `deploy-db` ジョブで `production` Environment の承認者が承認するとデプロイ（マイグレーションが無いリリースでは承認依頼なし） | Vercel Production | `docs/manual/dev-environment/ci-cd.md` |

- CI: `.github/workflows/ci.yml`（`develop` / `main` 向け PR と push で lint、型検査、テスト、ビルド、ローカル DB の reset と lint）
- 環境変数の雛形: `.env.example`、`.env.local.example`、`.env.production.example`。`.env.local` は `.gitignore:34` で除外済み
- `receipts` バケットは private です。署名 URL は `GET /api/receipts` が呼び出し元の RLS で読める、論理削除されていない取引・支援金参照を確認した場合だけ発行します。証憑ファイル自体の保持と閲覧権限は別です（[方針](../security/visibility-policy.md#領収書根拠書類)）。
- ローカル専用メモ `docs/prod_migration/task.md` には、本番移行の Step 1〜4（スキーマ適用、データのダンプとリストア、`receipts` ストレージの移行）が未チェックのまま残っています。実施済みかどうかはこのリポジトリからは確認できません

## 直近の開発履歴

`git log --oneline` の総数は 108 コミット（2025-11-27〜2026-10-22）。直近の主な流れは次のとおりです。

| 時期 | PR / コミット | 内容 |
| --- | --- | --- |
| 2026-10-22 | #38 `feature/dev-env-ci` | ローカル開発環境・CI/CD（staging/production）の整備、seed 整備、README 更新 |
| 2026-10-21〜22 | #36, #37 `feature/update-orchestra` | Claude Code Orchestra 設定の更新（アプリ機能の変更なし） |
| 2026-08-06 | #35 | 取引の UUID 参照検証スキーマ追加、`financial_account_id` の扱いを各部品に反映 |
| 2026-06-23 | #34 | 部員追加でメール重複時のエラーメッセージ改善 |
| 2026-06-15 | #33 | 経費申請で財布未選択時にデフォルト財布を補完 |
| 2026-06-14 | #32 | 部全体会計・財布別記録機能の追加 |
| 2026-12-06 | #94 | 登録・編集・承認時の取引財布選択と DB 保護 |
| 2026-06-11 | #31 | 大規模リファクタリング（認可の共通化、部品分割など） |
| 2026-05 | #26〜#30 | 会計管理画面の機能追加、役職フィルター、ユーザー名の Unicode 対応、ロール同期の修正 |
| 2026-04 | #24, #25 | 支援金申請の編集項目追加、使用時期、繰入金・収入対応 |
| 2026-03〜04 | （コミットのみ） | 領収書のファイル名にタイムスタンプ付与、対応形式の拡張、古い領収書ファイルの削除、セキュリティヘッダー、会計年度の自動更新 |

初回調査（2026-10-22）の時点では、`develop` のアプリ機能に関する最後の変更は 2026-08-06（#35）で、それ以降は開発環境と CI の整備が中心でした。その後の機能追加は上の機能表と [roadmap.md](roadmap.md) にあります。

## 未解決の Issue・PR

2026-12-15 時点の `gh issue list --state open` は 5 件です。

| Issue | 内容 |
|-------|------|
| [#79](https://github.com/tus-radio1/musenken-finance-app/issues/79) | 本番の Web Vitals を計測する（Speed Insights）と RLS の評価を最適化する |
| [#80](https://github.com/tus-radio1/musenken-finance-app/issues/80) | UI 統一の段階 4（表とカードの共通ラッパー、サイドバーの共通化、日本語フォント） |
| [#82](https://github.com/tus-radio1/musenken-finance-app/issues/82) | project-status ドキュメントの更新と、未使用コードの整理 |
| [#264](https://github.com/tus-radio1/musenken-finance-app/issues/264) | 領収書データアップロード時に、自動で申請項目の内容を推定し、オートフィルを行えるようにする。 |
| [#276](https://github.com/tus-radio1/musenken-finance-app/issues/276) | Supabase CLI v4 に向けて非推奨の指定を置き換える |

2026-12-03 のシステム調査で起票した Issue（#61〜#88）の状況は [roadmap.md](roadmap.md#2026-12-03-のシステム調査で起票した-issue) にあります。

初回調査（2026-10-22）の時点の記録:

- `gh issue list --state open --limit 50`: **0 件**（`gh auth status` でログイン済みを確認したうえで空の結果）
- `gh pr list --state open`: **0 件**
- 参考までに、クローズ済みの Issue は #2・#4〜#7 の 5 件で、すべて 2026-03-25 にクローズされています（学籍番号検索エラー、経費申請の詳細閲覧・編集、支援金の新規申請不可、`/admin/users` の削除、「申請拒否」に変更できない問題）
- 利用者から要望が出ている「領収書の D&D アップロード」は Issue として登録されていません（2026-10-24 に対応済み）

## コード中の TODO

`app/`、`components/`、`lib/`、`utils/`、`supabase/`、`proxy.ts`、`next.config.ts` に対して `TODO|FIXME|XXX|HACK|未実装|仮実装|not implemented` を `grep` した結果、**該当は 0 件**です（`lib/database.types.ts` は除外）。

コメントで将来対応が示唆されている箇所は次のとおりです。

- 資金移動は `create_transfer` 内で両行を作成時に承認する（2026-10-25 対応）
- ~~`lib/rate-limit.ts:8-9`: インメモリ実装なので、複数インスタンス環境では Redis などが必要、という注記~~ 2026-10-24 に Supabase の固定窓カウンターへ永続化し、この注記はなくなった

## 領収書アップロード（現行フローと過去の改修記録）

### 現行フロー（2026-12-10）

`useReceiptUpload()` が選択ファイルを準備・検証し、`createReceiptUploadUrlAction()` にサイズと MIME だけを渡します。サーバーは認証・Tier 7・レート制限を確認してサーバー生成パスの署名付きアップロード URL を発行し、ブラウザが `uploadToSignedUrl()` で Storage に直接送信します。送信後は `completeReceiptUploadAction()` が所有パスと Storage の実サイズ・MIME・拡張子を確認してから、フォームに相対パスを返します。ファイル本体は Server Action を通りません。

共有上限は `lib/receipt-upload.ts` の 10 MiB（10,485,760 bytes）です。private な `receipts` バケットも同じ byte limit と MIME 許可リストを持ちます。設定は新しいマイグレーションとテストで照合します。添付パスの形式 `${userId}/${uuid}.${ext}` は従来どおりです。

Issue #183 で、この直接アップロードに「サーバーが確認した領収書だけを添付できる」仕組みと、添付されなかったアップロードの自動削除を加えました。内容は次の節にまとめています。

以下の調査は 2026-10-24 時点の画面・実装を記録した履歴です。現在の実装説明としては上記を参照してください。

### 領収書アップロードの強化（Issue #183）

署名付き URL の発行は、これまで何も記録しませんでした。そのため、完了確認を飛ばして DB に直接パスを書く、存在しないパスや他人のパスを添付する、添付されないまま残るファイルを自動で片付ける、といったことができませんでした。#183 では次の 3 つを加えています。

1. **アップロードの記録（`receipt_upload_intents`）**: 署名付き URL を発行するたびに、パス・所有者・申告したサイズと MIME・有効期限を 1 行記録します。service-role だけが読み書きでき、一般の利用者や管理者の画面からは見えません。
2. **完了時の確認**: `completeReceiptUploadAction()` が、記録の所有者と一致すること、清掃対象になっていないこと、Storage の実サイズと MIME が申告と同じであることを確認します。さらに、ファイルの先頭の数 byte（最大 1 KiB の範囲読み取り）を調べ、JPEG・PNG・GIF・WebP・TIFF・BMP・HEIC / HEIF・PDF の形式の印と合っているかを確認します。すべて通ると、記録に `verified_at` を付けます。同じパスの再確認は何度行っても結果は変わりません。
3. **DB のガード（`zy_guard_receipt_attachment`）**: 取引・支援金に領収書や根拠書類のパスを添付するとき、ログイン中の利用者による書き込みは DB のトリガーが検査します。呼び出し元自身のパスであること、Storage に実在してサイズと MIME が許容内であること、記録があるものは `verified_at` が付いていること、清掃対象でないことが条件です。admin・会計の直接書き込みや、`create_transfer` などの RPC 経由も同じです。変更しない値と、値を消す操作は従来どおり通ります。条件の詳細は [閲覧方針](../security/visibility-policy.md) にあります。

#### 添付されなかったアップロードの自動削除

- **対象**: 記録がある（#183 以降に発行された）パスのうち、発行から 24 時間以上たち、どの取引・支援金・提出履歴・削除履歴からも参照されていないものです。記録のない既存のファイルは対象にしません。
- **実行**: GitHub Actions の `.github/workflows/receipt-cleanup.yml` が毎日 03:41（JST）に `main` で動きます。手順は `scripts/cleanup-receipt-uploads.mjs`（`npm run cleanup:receipts`）です。
- **削除の手順**: 候補を取得したあと、1 件ごとに `claim_receipt_cleanup` で「参照されていない」ことを DB のロック下で再確認して削除対象として記録し、Storage の API でファイルを削除し、最後に記録へ `deleted_at` を付けます。SQL でファイルを直接消すことはしません。再確認で参照が見つかったパスは削除せず残します。Storage の削除に失敗したパスは記録をそのまま残し、翌日にやり直します。
- **最初は dry-run**: 既定では件数を数えるだけで、何も変更しません。`RECEIPT_CLEANUP_APPLY` を `true` にするか、手動実行で `apply` を選んだときだけ実際に削除します。ログに出るのは件数だけで、ファイルのパスや利用者の ID は出しません。1 回の実行で処理するのは最大 5,000 件（500 件 × 10 回）で、超えた分は翌日に回ります。
- **失敗時**: 失敗が 1 件でもあるか、DB への問い合わせがエラーになると、ジョブは失敗し Healthchecks の `receipt-cleanup-daily` が通知します。手順は [監視の手順](../operations/monitoring.md#6-receipt-cleanup-daily) にあります。
- **既存の孤立ファイル 58 件は削除しません**（2026-10-25 のユーザー決定は変わりません）。記録がないため、自動削除の対象になりません。

導入は段階的です。DB のガードを先に反映し、続いてアプリ側（記録の書き込みと先頭 byte の確認）、最後に清掃ジョブを dry-run で動かします。アプリ側が反映されるまでは、新しい DB のガードは「記録のないパス」として扱い、実在とメタデータの確認だけを行います（従来どおりの動作です）。このあいだは清掃の対象も 0 件です。

### 2026-10-24 時点の処理の流れ

1. **ファイル選択**: 非表示の `<Input type="file" accept="image/*,.pdf">` を、ボタンの `onClick` から `document.getElementById(...).click()` で開く方式です。D&D、クリップボードからの貼り付け、複数ファイル選択はありません。
2. **クライアント側の検証**: **ありません**。選んだファイルはそのまま state に入り、形式やサイズは送信時にサーバーで初めて検証されます。
3. **画像圧縮**: `lib/image.ts` の `compressImageToWebp()` が、PDF 以外を Canvas で最大 1200px、品質 0.7 の WebP に変換します。
4. **アップロード**: `uploadReceiptAction()`（`app/actions.ts:73-160`）が Server Action として受け取ります。処理内容は次のとおりです。
   - 認証チェック
   - レート制限（1 ユーザーあたり 10 回 / 時、`lib/rate-limit.ts:137-139`）
   - MIME 形式の許可リスト（`app/actions.ts:99`、9 種）
   - サイズ上限 10MB（`app/actions.ts:118`）
   - ファイル名のサニタイズ
   - service role で Storage にアップロード（`app/actions.ts:152`、`upsert: true`）
5. **保存先**: Supabase Storage の `receipts` バケット直下です。DB には相対パスだけを `transactions.receipt_url` / `subsidy_items.receipt_url` / `subsidy_items.evidence_url` として保存します。1 レコードに 1 ファイルです。
6. **表示**: `${NEXT_PUBLIC_SUPABASE_URL}/storage/v1/object/public/receipts/<path>` という公開 URL を組み立てて表示します（`applications/page.tsx:53-72`、`subsidies/page.tsx:77-108`、`subsidies/manage/client-page.tsx:90`）。

### 2026-10-24 時点のファイル入力箇所（6 か所、4 ファイル）

| 用途 | ファイル | 行 | input の `id` | 送信処理 |
| --- | --- | --- | --- | --- |
| 経費の領収書（新規・編集） | `components/transaction/receipt-upload.tsx`（`transaction-form.tsx:472` から利用） | 66-90 | `receipt-upload` | `components/transaction-form.tsx:182-216` |
| 支援金の根拠書類（新規） | `components/subsidy-form.tsx` | 516-547 | `subsidy-evidence-upload` | `components/subsidy-form.tsx:162-185` |
| 支援金の領収書（申請者、承認後） | `components/subsidy/items-edit-dialog.tsx` | 85-120 | `receipt-upload`（経費フォームと同じ id） | `components/subsidy-items-table.tsx:195-209` |
| 支援金の根拠書類（申請者、承認前） | `components/subsidy/items-edit-dialog.tsx` | 355-385 | `evidence-upload` | 同上 |
| 支援金の根拠書類（管理者） | `app/(authenticated)/subsidies/manage/_components/manage-edit-dialog.tsx` | 188-215 | `admin-evidence-upload` | `subsidies/manage/client-page.tsx:251-260` |
| 支援金の領収書（管理者） | 同上 | 350-385 | `admin-receipt-upload` | `subsidies/manage/client-page.tsx:219-230` |

共通部品になっているのは経費用の `ReceiptUpload` だけです。残りの 5 か所は、同じマークアップをそれぞれの画面に直接書いています。プレビュー（画像のサムネイル、PDF アイコン）があるのも `ReceiptUpload` だけです。

### D&D 対応時の記録（2026-10-24）

1. **共通部品を新設または拡張する**: `components/transaction/receipt-upload.tsx` を汎用化するか、`components/ui/file-dropzone.tsx` のような部品を新しく作ります。ラベル、説明文、既存ファイルの表示（「登録済み(変更可)」）、プレビューを props で受け取れるようにし、上の表の 6 か所をすべて置き換えます。置き換えないと、D&D が使える画面と使えない画面が混在します。
2. **ドロップ処理**: `onDragEnter`、`onDragOver`（`preventDefault` が必須）、`onDragLeave`、`onDrop` で `e.dataTransfer.files[0]` を受け取ります。ドラッグ中はハイライトを表示します。ダイアログ内でドロップ領域を外したときにブラウザがファイルを開いて画面遷移しないよう、ダイアログ表示中は `window` の `dragover` / `drop` も抑止します。
3. **複数ファイルの扱い**: DB は 1 レコード 1 ファイル（`receipt_url` は単一の text 列）です。D&D は単一ファイルとして実装し、2 ファイル以上がドロップされたらエラーを表示するのが現実的です。複数枚に対応するには、テーブル設計の変更（別テーブル化）が必要になります。
4. **クライアント側の検証を追加する**: ドロップされたファイルは `accept` 属性の制限を受けません。許可形式と 10MB の上限を、ドロップ時点で検証してトーストで知らせる必要があります。許可リストは現在 `app/actions.ts:99` に直書きされているので、`lib/constants/` などに切り出してサーバーとクライアントで共有するのが望ましいです。
5. **id の重複をなくす**: `document.getElementById` で固定 id を参照する方式をやめ、`useRef` か React の `useId()` を使います。経費フォームと支援金の編集ダイアログは、どちらも `receipt-upload` という同じ id を使っています。
6. **アクセシビリティとモバイル**: ドロップ領域はキーボード（Enter / Space）で選択ダイアログを開けるようにし、`role="button"` と `aria-label` を付けます。スマートフォンには D&D がないため、タップでの選択（カメラ起動を含む）は今までどおり残します。
7. **設定変更は不要**: CSP の `img-src` は `blob:` を許可済み（当時は `next.config.ts` のヘッダー設定。2026-12-14 以降は `lib/csp.ts` で組み立て、`proxy.ts` が付与）なので、プレビュー表示のために設定を変える必要はありません。依存パッケージも、ネイティブの Drag and Drop API で足ります（`react-dropzone` の採用は任意です）。

## 当時の問題点（2026-10-24 時点の調査記録）

コードを読んで見つけた点です。実機での再現確認はしていません。

1. **PDF のサイズ上限が実質 5MB**: UI とサーバーは「最大 10MB」と案内しています（`receipt-upload.tsx:62`、`app/actions.ts:118`）。しかし `next.config.ts:8` の `serverActions.bodySizeLimit` は `"5mb"` です。PDF は圧縮されないため、5MB を超える PDF は Server Action の段階で失敗すると考えられます。画像は WebP に圧縮されるので通常は影響しません。
2. **HEIC / TIFF は多くのブラウザで処理に失敗する可能性**: `compressImageToWebp()` は `<img>` と Canvas でデコードします。そのため、HEIC や TIFF を描画できない Chrome / Firefox では `onerror` で reject され、「画像の処理中にエラーが発生しました」になる見込みです（`transaction-form.tsx:210-214`）。対応形式の案内と実際の挙動が一致していません。
3. **アップロード失敗時に元の領収書が消える**: `uploadReceiptAction` は、新しいファイルをアップロードする**前に**既存ファイルを削除します（`app/actions.ts:129-146`）。新しいファイル名には毎回ランダムな値が入るため、`existingPath !== sanitizedFileName` は常に真です。その後アップロードや DB 更新が失敗すると、DB には削除済みファイルへのパスが残り、リンク切れになります。
4. **孤立ファイル対策は対応済み（2026-10-25）**: 取引・支援金の作成失敗時は Server Action で、ダイアログを閉じた場合や書類差し替え後の保存失敗時は共通アップロード処理で、今回アップロードした未参照ファイルの整理を試みます。削除できるのは本人の `<userId>/` 配下にあるファイルだけで、旧 URL を正規化して論理削除済み行も含めた全参照と削除履歴を確認します。参照中・他人のファイル・削除済みレコードの証憑は削除しません。
5. **レート制限が会計担当の作業を止める可能性があり、防御としても効かない**: 上限は 10 回 / 時 / ユーザーです。管理画面では 1 件の編集で領収書と根拠書類の 2 回アップロードすることがあるので、5 件ほど処理すると上限に達します。一方で実装はインメモリ（`lib/rate-limit.ts:8-9`）なので、Vercel のように複数インスタンスで動く環境では制限が正しく効きません。また `subsidy-form.tsx:176-178` はサーバーのエラー文言を捨てて汎用メッセージを出すため、レート制限に達しても利用者には理由が分かりません。
6. **対応済み（2026-12-05）: 領収書と DB の閲覧権限を一致**: バケットは private です。署名 API は、呼び出し元が RLS で読める論理削除されていない参照行があることを確認します。孤立パスや削除済み行だけが参照する証憑は閲覧できません。
7. **対応済み（2026-12-05）: DB レベルの閲覧範囲**: 取引、支援金、部員、ロール、班、予算、集計 RPC に同じ閲覧方針を適用します。Tier 7 は本人の既存履歴を除き、共有データにアクセスできません。
8. **部全体グループの判定方法が食い違っている**: サーバーは `accounting_groups.type === "club"`（`ledger/actions.ts:64`）で判定し、クライアントはグループ名 `"部全体"`（`components/ledger-view.tsx:127`）で判定しています。グループ名を変えると、集計カードや拡張列が表示されなくなります。
9. **資金移動 UI は接続済み（2026-10-25）**: 部全体出納帳から会計・admin が利用できます。財布管理 UI は同日のユーザー判断で延期しました。
10. **文書の追従**: `docs/specification.md` は Git 管理外です。Tier 7 の閲覧範囲は [追跡対象の閲覧方針](../security/visibility-policy.md) が正です。経費申請の削除権限と支援金申請時の書類要件は本対応の範囲外です。
11. **デッドコード**: `app/(authenticated)/admin/actions.ts`、`admin/create-user.ts`、`lib/auth/permissions.ts` の `canManageFinancialAccounts` は、どこからも呼ばれていません。


## 領収書の保持方針と孤立ファイル調査（2026-10-25）

- **レコードを削除しても書類は証憑として保持します。** 取引の単件削除・班年度の一括削除・支援金に連動した取引削除・申請者の支援金削除で Storage のファイルは消しません。班年度データの削除は認証済み RPC 経由で実行し、DB トリガーが実行者を監査ログに記録します。物理削除された取引・支援金の内容と書類パスは DB トリガーが `audit_logs.old_data` に保存します。service-role など JWT がない操作では、実行者が未設定となる場合があります。
- 差し替えは新しいファイルのアップロードと DB 更新が成功してから旧ファイルを整理します。DB に残る参照が1件でもあれば、論理削除済み行の参照も含めて保持します。削除済みレコードの監査ログに残る書類も保持します。
- 整理時は DB に削除対象パスを記録し、その後同じパスを添付する書き込みを拒否します。参照確認と Storage 削除の間に別の行がそのパスを添付する競合を防ぎます。削除に失敗した場合も対象パスは再利用せず、書類を再アップロードします。
- ブラウザの強制終了・通信断や Storage 障害で整理できなかったファイルは残る場合があります。#183 以降に発行されたアップロードは、上記の日次ジョブが 24 時間後に削除します。既存ファイルを含む全体は、以下の読み取り専用レポートで調べます。

### 読み取り専用の孤立ファイルレポート

`scripts/report-orphan-receipts.mjs` を `npm run report:orphans` で実行します。`SUPABASE_URL` と `SUPABASE_SERVICE_ROLE_KEY` を環境変数で指定してください。キーはログや Git に残さないでください。

**本番への実行は読み取り専用でも事前承認が必要です。本番では承認を受けたメインエージェントだけが実行します。** この対応ではローカル Supabase に対してのみ実行しています。

レポートは `receipts` の全フォルダと全ページ、`transactions.receipt_url`、`subsidy_items.receipt_url` / `evidence_url`、`audit_logs.old_data` / `new_data` の書類項目を調べます。参照には論理削除済み行も含め、旧形式の完全 URL はバケット内のオブジェクト名に正規化します。

未参照ファイルを次の2種類に分け、全体・分類別の件数とバイト数、各ファイルの名前・サイズ・作成日時を出力します。

- `in_audit_log`: 監査ログ内に名前が見つかった書類。削除済みレコードなどの証憑として保持します。
- `never_referenced`: 現在の行にも監査ログにも名前が見つからない、アップロードごみの候補。過去の監査記録不足もあり得るため、自動削除の根拠にはしません。

**削除モードはありません。** ファイルを削除する判断や実行は別途承認・調査の対象です。2026-10-25 の既存調査では412ファイル中58件（約11.8 MB）が現在の行から未参照でしたが、これは削除可能数ではありません。

#### レポートの拡張（Issue #183）

上の説明は 2026-10-25 時点の内容です。#183 で、レポートは次のように変わりました。出力の既存の行（`objects=`、`orphans=`、`in_audit_log:`、`never_referenced:`）は同じ形のままです。

- 参照に `subsidy_item_filings.receipt_paths` と `snapshot`（提出時点の書類）を加えました。提出済みの書類は、元の行が変わっても孤立ファイルとして数えません。
- 孤立ファイルごとの行の末尾に、削除対象の記録（`claimed` / `unclaimed`）と、アップロード記録の状態を付けました。状態は `pending_within_24h`（発行から 24 時間未満）、`verified_unattached`（確認済みで未添付）、`never_verified`（完了確認が行われていない）、`intent_deleted`（自動削除済み）、`legacy_no_intent`（#183 より前で記録なし）です。件数とバイト数は `cleanup_claim=` と `intent_state=` の行にまとめて出力します。
- 参照先のファイルが Storage に存在しない行を `dangling_references:` として、件数と一覧（参照元の列、行 ID、パス）で出力します。DB のガードが「ファイルの実在」を求めるため、導入前に確認しておく項目です。
- 引き続き読み取り専用です。本番への実行は事前承認が必要です。

## 支援金購入のアプリケーション層（PR5b・2026-12-08）

- 購入の登録・既存経費への紐付け・変更・論理削除・承認／却下／返金を、PR5a の認証済み RPC へ接続します。取引と全品目のバージョンを照合し、競合時は再読み込みして確認し直します。従来の直接更新経路は購入リンクのある取引を拒否します。
- 内訳は実購入額で、領収書総額との差は「支援金対象外の経費（部費で負担する部分）」です。算定額を超える購入も入力可能です。領収書は経費に所有させ、通信結果が不明な登録ではアップロードと同じ登録番号を保持します。
- 申請者の購入入口、会計・admin の既存経費紐付け、PC・スマートフォンの購入承認と任意の品目別領収書同時確認を追加します。自分の購入は admin も判断できません。確認済み内容の編集は理由付きで再承認し、返金済みの編集・削除は停止します。
- 却下された購入は履歴として残し、本人は新しい経費申請を作成します。審査通過前の品目への紐付けは、当時は行わない決定でした（**2026-12-13 の #215 で変更。審査前の品目にも紐付けられます。下の「#215 PR B1」を参照**）。過年度・財布の制限を維持します。
- **本番の `subsidy_linked_ledger_enabled` は `false` のままでした（当時の記録。2026-12-10 に有効化済み）。** 当時は新規入口を表示していませんでした。既存 linked 購入がある場合の詳細表示・許可された保守は残していました。PR5c の直接書込制限は、互換性を確認した本アプリ層の後に適用します。
- PR6: 一般の linked 状況変更・提出固定・保存・未執行／再開。PR7: 支援課の確定額による入金（自動見込額なし）。PR8: 従来品目の変換・照合。本対応で移行・入金作成・固定開始は行いません。

## 経費申請フォームの支援金品目チェックリスト（#215・2026-12-13）

- 経費申請 `/applications`（支出の新規申請）に、本人の支援金品目の一覧を表示するようにしました。今年度・削除されていない・進行中（受付中から領収書提出済まで）の本人品目をすべて並べ、グループを選ぶ前から見えます。
- 紐付けできる品目（受付中・受付済・申請中・審査通過のいずれかで `linked`・提出による固定なし）だけチェックでき、できない品目は灰色にして理由を表示します。理由は「領収書受領済のため会計に相談してください」「支援課へ提出済みのため紐付けできません」「会計が移行処理を行う品目です」「会計グループが違うため別の経費申請に分けてください」「この会計グループには経費を申請できません」です。ダッシュボードのスマートフォン用の新規登録ボタンから開く経費フォームにも、同じチェックリストが出ます。判定は `lib/expense-subsidy-items.ts` の `classifyExpenseSubsidyItem` で行い、最終的な可否は従来どおり DB の RPC が決めます。
- チェックした品目の内訳金額は空欄で、自動入力しません。未入力のまま登録しようとすると、その品目に「実際に支払った金額を入力してください」と表示します。グループ未選択でチェックすると、その品目のグループがフォームに設定され、別グループの品目は選べなくなります。送信は従来どおり、内訳があれば購入として、なければ通常の経費申請として登録します。
- 「購入を記録」、紐付け済みの購入の編集、会計の画面は変更していません。DB・RPC・RLS の変更はなく、アプリだけのリリースです。
- 申請者向けの「支援金購入を記録」入口の候補（`readEligiblePurchaseItems`）にも、今年度の品目だけを対象にする条件を追加しました（過年度の品目は RPC が拒否するため）。会計・admin 向けの候補は変えていません。
- 登録済みの経費申請への後からの紐付け（申請者本人による）は、この変更に含みません（その後 #215 PR B1 で追加しました）。

## 審査前の支援金品目への紐付けと、申請者による後からの紐付け（#215 PR B1・2026-12-13）

- 以前の決定（PR5 Q2 = A「審査通過前の品目には紐付けない」）を変更しました。購入を、受付中・受付済・申請中の品目にも紐付けられます。支援金が出なかった場合、購入は部費の支出として残ります。領収書受領済以降・却下系・旧方式の品目には従来どおり紐付けられません。
- 申請者は、自分が作成した承認待ちの経費申請に、自分の品目を後から紐付けられます。経費申請の行の操作メニューに「支援金品目に紐付け」を追加しました（PC・スマートフォン共通。領収書がないときは押せず、購入が紐付いた経費申請・承認後の経費申請・過年度の経費申請には表示しません）。ダイアログは新規申請と同じ品目チェックリストで、会計グループは経費申請のものに固定です。サーバー処理は既存の `linkExistingSubsidyPurchase` を使い、データベース側の `link_existing_subsidy_purchase` が申請者の枝（本人作成・承認待ち・初回のみ・本人の品目）を判定します。
- 審査前の品目には「審査前の品目です。支援金が出なかった場合、この購入は部費で負担します」を、チェックリスト・ダイアログ・「購入を記録」に表示します。会計の承認ダイアログには「審査前の支援金品目を含みます。…」を表示します。
- 受付済の品目の却下・申請中の品目の申請拒否では、紐付いた購入は残り、出納帳・経費申請に「支援金対象外（却下）」「支援金対象外（申請拒否）」を表示します。
- 申請額は、購入が紐付いていても審査通過前は変更できます（申請者は受付中、会計・admin は受付中・受付済・申請中）。会計グループ・申請者・年度は固定です（`subsidy_item_linked_content_locked` のメッセージを更新）。審査通過以降は申請額も固定です。
- 会計・admin は、購入が紐付いた受付済・申請中の品目を、理由付きで受付中へ戻せます（`lib/subsidy-status.ts` の判定を更新。確認画面に説明を表示）。
- 購入が紐付いた受付中の品目を申請者が削除しようとすると、「経費申請が紐付いているため削除できません。…」と表示します（紐付けの有無を先に確認し、外部キー違反 23503 も同じ文言にします）。
- DB 変更は B1 のコミット（マイグレーション `20261216100000_issue215_pre_approval_purchase_links.sql`）です。この変更はアプリ側で、データベースと同じリリースで反映します。
- 紐付けをすべて外す操作（「支援金の紐付けを外す」）は、次の節の B2 で追加しました。

## 支援金の紐付けをすべて外す（#215 PR B2・2026-12-14）

- 購入が紐付いた経費申請から、支援金品目への紐付けをすべて外して、通常の経費（部費で負担）に戻せます。金額・領収書・財布・承認の状態は変わらず、出納帳・予算・財布の残高も変わりません。
- 外せる人: 申請者は自分が作成した承認待ちの経費申請（自分の品目だけが紐付いているとき）、会計・admin は承認待ちまたは承認済み（承認者が記録された旧状態の承認済み相当を含む）の経費申請です。承認済みでは理由の入力と確認のチェックが必須で、承認は保持されます（監査ログの `approval_preserved`）。精算済み・却下済みの経費申請は外せません（精算済みは admin の「紐付けを訂正」）。
- 品目の状態: 受付中・受付済・申請中・審査通過・却下・申請拒否は外せます。未執行（再開が先）・領収書受領済（審査通過へ戻すのが先）・提出済み以降は外せません。過年度は admin だけです。
- 画面: 経費申請 `/applications`（PC・スマートフォン）と出納帳 `/ledger` の行の操作メニューに「支援金の紐付けを外す」を追加しました（`components/transaction/unlink-subsidy-dialog.tsx`、権限判定は `canUnlinkSubsidyPurchase`）。サーバー処理は `unlinkSubsidyPurchase`、データベースは新しい `unlink_subsidy_purchase`（マイグレーション `20261217100000_issue215_unlink_subsidy_purchase.sql`。購入機能フラグが無効でも使えます）です。監査ログには「支援金の紐付けをすべて外す」と表示します。
- 新しいデータベース関数があるため、`lib/database.types.ts` を再生成しました。

## 支援金の提出・訂正のアプリケーション層（PR6b・2026-12-08）

- 支援金管理の状況変更を linked 品目に対応させました。RPC の確認結果（確認済み購入額・未承認件数・申請額・算定額）、一部購入の確認、提出時の固定の確認、未執行の説明、提出済みの固定が残る旨を表示します。PR6a の新しい警告・阻害要因・結果項目を受け付け、反映済みの変更を失敗と表示しないようにしました。
- 提出済み品目の「提出済（ロック）」表示、備考だけの編集、購入が紐付いた品目の申請者・会計グループ・申請額の固定、紐付いた購入と提出記録の詳細表示（会計・admin のみ）を追加しました。
- admin 専用の「紐付けを訂正」（返金済み linked 購入の解除・配分変更・追加）を、確認（dry-run）・理由必須・確認チェック・本人関与の警告付きで追加しました。品目の追加はサーバー側でフラグを読み、無効なら表示しません。
- 領収書の整理で、提出記録に含まれる領収書を参照中として残すようにしました（取得失敗時は削除しません）。
- **本番の `subsidy_linked_ledger_enabled` は `false` のままです（当時の記録。2026-12-10 に有効化済み）。** linked 品目は本番に存在しないため、新しい表示・操作は現れません。PR6c（購入が紐付いた品目の内容変更を DB で拒否）は本対応の本番反映後に適用します。

## 購入が紐付いた品目の直接書き込みの禁止（PR6c・2026-12-08）

- マイグレーション `20261208170000_subsidy_pr6_linked_item_guards.sql`: 紐付け（購入・入金のどちらでも）がある linked 品目の会計グループ・申請者・年度・申請額を、Data API から変更できないようにしました（`subsidy_item_linked_content_locked`）。同じ値の再書き込みは通ります。従来方式の品目と、紐付けのない linked 品目は変わりません。領収書受領済の間に申請額を上げて、一部購入の確認を無効にすることもできなくなりました。
- 有効な購入・入金（論理削除されておらず、却下されていないもの）が紐付いた linked 品目は論理削除できません（`subsidy_item_linked_delete_locked`）。削除された品目に紐付いた購入は承認・返金・変更・訂正ができなくなるためです。実際に支出した購入は、品目を削除せず「未執行」にします。購入を誤って紐付けた場合だけ、未返金の購入は削除（または付け替え）し、返金済みの購入は admin が紐付けを訂正してから、品目を削除します。
- 提出時の変更履歴に、実際に有効な一部購入の確認（領収書受領済で確認済みのもの）を記録するようにしました。
- 画面の改善: 状況変更の確認で未承認の購入を「確認できない購入」に重ねて数えないようにしました。提出記録の「一部購入（確認済み）」は確認の記録に基づいて表示します。紐付け訂正の実行ボタンは二重に送信せず、結果が不明なときは再読み込みするまで再実行できません。編集画面の「会計区分」を「会計グループ」にそろえました。紐付けの固定は入金の紐付けも対象にしました。
- 本番の機能フラグは `false` のままです。

## 支援課入金のアプリケーション層（PR7 7b・2026-12-09）

- 7a の入金 RPC（`create_subsidy_grant`・`confirm_subsidy_grant`・`cancel_subsidy_grant`・`complete_subsidy_grant_items`・`void_subsidy_grant`）を、支援金管理の画面とサーバー処理（`app/(authenticated)/subsidies/grant-actions.ts`）に接続しました。入力と結果は `lib/subsidy-grant.ts` で厳密に検証し（金額は安全な整数）、未知の結果形式は失敗として扱います。
- 「支援課入金を登録」: 同じ会計グループの領収書提出済品目へ配分します（申請者が異なってもよい）。配分額の自動入力・受領見込み額の計算はしません（Q4 = C）。有効な口座が1つなら初期選択します。通信結果が不明なときは同じ登録番号で再送信でき、取消後の登録し直しは新しい登録番号を使います。
- 確認・取消・記録済み入金での受領完了・記録の訂正（admin のみ、Q1 = A）は、確認内容の表示（dry-run）を経てから実行し、二重送信を防ぎます。競合時は自動で再試行せず最新の状態を読み込み、結果が不明なときは再読み込みするまで再実行できません。再送で返った結果の版数は次の操作に使いません。
- 品目ごとの集計（実受領額・入金確認待ち・修正中）と入金履歴を `lib/subsidy-grant-data.ts` で利用者の RLS のまま読み込みます。閲覧できない入金がある品目は金額を出しません。
- 状況変更の確認に、入金に関する新しい阻害要因（`subsidy_grant_rpc_required`・`subsidy_pending_grant_requires_cancel`・`subsidy_grant_prevents_unexecuted`）と結果項目を反映しました。入金の取引は出納帳で通常の承認・編集・削除ができません。変更履歴に入金操作の表示を追加しました。
- テスト: Vitest（入力・結果の検証、プレビューの無効化、登録番号の扱い、権限、集計、表示）と E2E `e2e/subsidy-grant.spec.ts`（14 シナリオ）を追加しました。
- **本番の `subsidy_linked_ledger_enabled` は `false` のままです（当時の記録。2026-12-10 に有効化済み）。** 有効化は PR8 で行います。

## 支援課入金の直接書き込みの禁止（PR7 7c・2026-12-09）

- マイグレーション `20261208190000_subsidy_pr7_grant_write_guards.sql`: 入金が紐付いた取引を、Data API（`authenticated`・`anon`）から物理削除・変更できないようにしました（`subsidy_grant_rpc_required_for_write`）。確認待ち・確認済み・取消済み・論理削除済みの入金をすべて同じように保護します。変更できるのは備考だけで、全列を送る更新でも備考以外が同じ値なら通ります。今後追加される列も既定で変更不可です。
- このエラーは、従来の入金向けエラー（PR4 の T3〜T5、7a の確認済み入金の固定）より先に返ります。入金の RPC・サービスロール・マイグレーションは対象外で、紐付けのない収入・購入の取引の動作も変わりません。紐付けテーブルには引き続き Data API からの書き込み権限がありません。
- 出納帳の通常の承認・編集・削除のサーバー処理（`app/actions.ts`）も、入金が紐付いた取引（取消済みを含む）を書き込み前に拒否し、「支援課入金の専用操作から変更してください」と表示します（7b レビュー N1）。
- テスト: pgTAP `subsidy_grant_write_guards.test.sql`、並行実行スクリプトに「確認中の入金への直接編集」「備考の直接編集中の確認」の 2 件、Vitest `tests/actions/subsidy-grant-direct-refusal.test.ts` を追加しました。
- 7b のアプリを本番に反映した後に適用します。7c 適用後に入金を保守できるのは 7b 以降のアプリだけです。
- 本番の機能フラグは `false` のままです（当時の記録。2026-12-10 に有効化済み）。

### 支援金の旧方式からの移行

会計・管理者向けに、今年度の移行対象一覧とプレビューを用意している。プレビューはフラグ無効時にも利用できる。有効化は運用担当者が手順書に沿って実施する。[有効化手順](../subsidy-migration/flag-on-runbook.md)
