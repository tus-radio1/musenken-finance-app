# 業務フロー（役職別・画面別）

調査日: 2026-12-03 / 対象ブランチ: `docs/p2-wrapup`（コミット `93004ee` 時点）

## このドキュメントの目的

現在のシステムで「誰が・どの画面で・何をできるか」と「申請から記帳までの流れ」を、コードから読み取ってまとめたものです。UI/UX 改善の検討材料として、各節に書き込み欄を用意しています。

- 記述はすべてコード（`app/`、`components/`、`lib/`、`supabase/migrations/`、`supabase/seed.sql`）にもとづきます。根拠は `ファイル:行` で示します。
- コードだけでは決められない点は「要確認」と書いています。
- 機能の完成度、ロードマップ、UI の統一方針は既存ドキュメントにあるため、ここでは繰り返しません。
  - 機能一覧と完成度: [`../project-status/features.md`](../project-status/features.md)（一部の記述は 2026-10-22 時点のもので、承認者や旧 admin 画面などは現在のコードと異なります）
  - ロードマップと未決事項: [`../project-status/roadmap.md`](../project-status/roadmap.md)
  - UI の現状と統一方針: [`../project-status/ui-design.md`](../project-status/ui-design.md)
  - 権限の決定事項（D1〜D9）: `.claude/docs/plans/p1-typed-permissions.md` の §10
  - 会計ロールの分離方針: `.claude/docs/plans/accounting-role-split.md`

## 読み方

| ファイル | 内容 | こんなときに読む |
| --- | --- | --- |
| [`by-role.md`](by-role.md) | 役職ごとの責務、使う画面、典型的な手順、できないこと | 「会計の人は普段どう操作するか」を追いたいとき |
| [`by-screen.md`](by-screen.md) | 画面（ルート）ごとの目的、表示内容、役職別の操作、状態遷移、画面遷移 | 特定の画面を改善したいとき |
| [`flows.md`](flows.md) | 複数の役職にまたがる業務の流れ（シーケンス図）とステータス遷移図 | 申請から記帳までの全体像を見たいとき |

各節の末尾には次の 2 種類の欄があります。

- `> **UI/UX メモ:** （未記入）` … 書き込み用の空欄です。気づいたことを自由に追記してください。
- `> **気づき（自動調査）:**` … コードを読んで見つけた手間や分かりにくさです。実機での再現確認はしていません。

## 役職の一覧

役職は `roles` テーブルの行で、`user_roles` で部員に割り当てます。1 人が複数の役職を持てて、権限は持っている役職の和になります（`lib/roles/parse.ts:50-79`）。

| 役職（このドキュメントでの呼び名） | 判定方法 | 定義場所 | 主な権限 |
| --- | --- | --- | --- |
| 管理者（Admin） | `roles.type = 'admin'`（名前は問わない。seed では `Local Admin`） | `lib/roles/constants.ts:2`、`lib/roles/parse.ts:53`、DB 関数 `is_admin()`、`supabase/seed.sql:25-31` | すべての操作。過年度データの編集、自分の取引の承認ステータス修正（監査ログ必須の非常用手段）、パスワードリセット、保護された役職の付け替えは管理者だけ |
| 会計 | `roles.name = '会計'`（`type` は `accounting`） | `lib/roles/constants.ts:12`、`lib/roles/parse.ts:54-56`、DB 関数 `has_role('会計')`、`supabase/migrations/20261023110000_set_accounting_role_type.sql`、`supabase/seed.sql:33-39` | 経費の承認・却下、取引の編集・削除、部全体会計の記帳と資金移動、支援金管理、予算管理（現年度）、部員管理（一部）、変更履歴の閲覧、金庫の枚数の記録 |
| 部長・副部長 | `roles.name = '部長'` / `'副部長'` | `lib/roles/constants.ts:13-14`、`lib/roles/permissions.ts:47-56`、DB 関数 `can_view_club_ledger()`（`supabase/migrations/20261022150000_club_ledger_readonly_for_bucho.sql`） | 全グループと部全体会計の出納帳を閲覧（部全体会計は閲覧のみ）、全グループへの経費申請、部員管理（一部） |
| グループ所属ロール（班長など） | `roles.accounting_group_id` が設定された役職（`type` は `leader` や `general`） | `lib/roles/permissions.ts:58-63`（`hasRoleInGroup`）、DB 関数 `can_file_into_group()`（`supabase/migrations/20261024100000_guard_transaction_approval_and_filing.sql:11-29`） | 所属グループの出納帳の閲覧と、そのグループへの経費申請。`type = 'leader'` であっても承認・予算編集・他人の取引の編集はできない（決定事項 D1・D4・D6） |
| 仮部員 | `roles.name = '仮部員'` | `lib/roles/constants.ts:15`。部員追加時に自動付与（`app/(authenticated)/members/manage/actions.ts:180-196`） | 権限の判定には使われない（ロールなしと同じ扱い） |
| OB・OG | `roles.name = 'OB・OG'` | `lib/roles/constants.ts:16`。退部処理で付与（`app/(authenticated)/members/manage/actions.ts:359-398`） | 権限の判定には使われない（ロールなしと同じ扱い） |
| ロールなし（画面表示は「一般部員」） | 役職を 1 つも持たない | `app/(authenticated)/members/page.tsx:64` で「一般部員」と表示するだけで、`roles` の行はない | ログイン後の共通画面のみ |

補足:

- `会計` という名前のシステム用アカウント（ログイン不可）が seed で作られ、取引の `created_by` / `approved_by` の既定値として使われます（`supabase/seed.sql:41-89`、`lib/system-config.shared.ts:1-2`）。
- 「仮部員」「OB・OG」の役職行は migration にも `supabase/seed.sql` にもなく、本番 DB にだけある前提でコードが書かれています（名前で検索している。`app/(authenticated)/members/manage/actions.ts:181-185`、`:360-364`）。本番 DB に 2 行があることは確認済みです（2026-12-03）。ローカル環境には行がありません。**要確認**: 本番での `type`（`general` でないと管理者以外が付け外しできない）。
- 役職の行（`roles`）を追加・編集する画面はありません。旧管理画面 `/admin/users` は廃止済み（`app/(authenticated)/admin/users/page.tsx`）で、役職の定義は DB を直接操作する必要があります。**要確認**: 本番にどの役職行（とくにグループ所属ロール）が存在するか。
- 会計グループの種別 `accounting_groups.type` も閲覧範囲に影響します。`general` または未設定のグループは全員に公開され、`club` は部全体会計、それ以外（本番の `team` など）は所属者と全グループ閲覧権限のある役職だけが見られます（`lib/roles/permissions.ts:69-89`、`supabase/migrations/20261024100000_guard_transaction_approval_and_filing.sql:8-10`）。

## 役職 × 画面のアクセス表

凡例: **操作** = 閲覧と書き込みができる / **閲覧** = 見るだけ / **一部** = 条件付きで操作できる（注記参照） / **不可** = 入れない（ナビにも出ない）

| 画面 | ルート | 管理者 | 会計 | 部長・副部長 | グループ所属ロール | 仮部員・OB・OG・ロールなし |
| --- | --- | --- | --- | --- | --- | --- |
| ログイン | `/login` | 操作 | 操作 | 操作 | 操作 | 操作 |
| ホーム | `/` | 操作 | 操作 | 操作 | 操作 | 操作 |
| 経費申請 | `/applications` | 操作 | 操作 | 操作 | 操作 | 操作 |
| 支援金申請 | `/subsidies` | 操作 | 操作 | 操作 | 操作 | 操作 |
| 出納帳 | `/ledger` | 操作 | 操作（※1） | 閲覧（※2） | 閲覧（※3） | 閲覧（※4） |
| 部員情報 | `/members` | 閲覧 | 閲覧 | 閲覧 | 閲覧 | 閲覧 |
| 予算管理 | `/budget` | 操作 | 一部（※5） | 不可 | 不可 | 不可 |
| 支援金管理 | `/subsidies/manage` | 操作 | 一部（※5） | 不可 | 不可 | 不可 |
| 部員管理 | `/members/manage` | 操作 | 一部（※6） | 一部（※6） | 不可 | 不可 |
| 変更履歴 | `/audit-logs` | 閲覧 | 閲覧 | 不可 | 不可 | 不可 |
| 金庫の枚数 | `/cash-box` | 操作 | 操作 | 不可 | 不可 | 不可 |
| 設定 | `/settings` | 操作 | 操作 | 操作 | 操作 | 操作 |
| 旧ユーザー管理 | `/admin/users` | 不可（404） | 不可（404） | 不可（404） | 不可（404） | 不可（404） |

- ※1 現年度のみ操作でき、過年度は閲覧のみ（`app/(authenticated)/ledger/page.tsx:62-64`）。自分の取引は承認できない。
- ※2 全グループと部全体会計を閲覧できる。自分の受付中（`pending`）の取引だけは編集できる。
- ※3 公開グループ（`type` が `general` か未設定）と所属グループを閲覧できる。自分の受付中の取引だけは編集できる。
- ※4 公開グループのみ閲覧できる。自分の受付中の取引だけは編集できる。
- ※5 現年度は操作でき、過年度は閲覧のみ（`lib/roles/permissions.ts:210-217`、`app/(authenticated)/subsidies/manage/page.tsx:50-57`）。
- ※6 部員の追加・情報編集はできる。役職の付け替えは「権限に影響しない役職」（仮部員・OB・OG など）だけで、パスワードリセットは管理者専用（`lib/roles/assignment.ts:28-33`、`app/(authenticated)/members/manage/actions.ts:502-503`）。

このほか、画面ではない URL として領収書閲覧用の `/api/receipts?path=...` があります。ログイン済みなら誰でも短時間有効な署名付き URL にリダイレクトされます（`app/api/receipts/route.ts:1-12`）。

## 画面数

有効な画面は 11 個（`/login` と、ログイン後の 10 画面）です。廃止済みの `/admin/users` は数に含めていません。

> **UI/UX メモ:** （未記入）
