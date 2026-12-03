# 役職をまたぐ業務フロー

複数の役職が関わる業務を、開始から完了まで通しでまとめます。役職の定義は [`README.md`](README.md)、画面ごとの操作は [`by-screen.md`](by-screen.md) を参照してください。

図の中の「会計」は、特に断りがない限り「会計または管理者」を指します。両者の違い（過年度の扱いなど）は本文に書いています。

---

## 1. アカウント作成から初回ログインまで

部員が自分でアカウントを作る画面はなく、部員管理の権限者（管理者・会計・部長・副部長）が登録します。

```mermaid
sequenceDiagram
    actor M as 部員管理の権限者
    participant UI as 部員管理 /members/manage
    participant S as Server Action addMember
    participant A as Supabase Auth
    actor N as 新入部員
    participant L as ログイン /login

    M->>UI: 「部員を追加」名前・学籍番号・学年
    UI->>S: addMember
    S->>A: ユーザー作成（メール = 学籍番号@ed.tus.ac.jp、初期パスワード = 学籍番号から算出）
    S->>S: profiles を作成、「仮部員」役職を付与
    S-->>UI: 初期パスワード
    UI-->>M: トーストに 15 秒表示
    M-->>N: 初期パスワードを口頭などで伝える
    N->>L: 学籍番号 + パスワード
    L-->>N: ホーム / へ
    N->>N: （任意）設定でパスワード変更
```

根拠: `app/(authenticated)/members/manage/actions.ts:100-191`、`lib/account.ts:31-43`、`app/login/actions.ts:12-53`。

> **気づき（自動調査）:**
> - 初期パスワードは画面上で 15 秒しか見えず、権限者が本人へ伝える手段はシステムの外にあります（`add-member-dialog.tsx:45-48`）。
> - 初期パスワードは学籍番号から計算でき、初回ログイン時の変更も強制されません（`lib/account.ts:31-34`）。
> - 「仮部員」の役職行が DB にないと、付与は黙って省かれます（`actions.ts:177-186`）。**要確認**。

> **UI/UX メモ:** （未記入）

---

## 2. 経費の申請 → 承認 → 出納帳への反映

```mermaid
sequenceDiagram
    actor P as 申請者（全員）
    participant AP as 経費申請 /applications
    participant DB as transactions
    actor K as 会計・管理者
    participant LG as 出納帳 /ledger

    P->>AP: 「＋ 新規申請」収支・グループ・日付・金額・概要・領収書（任意）
    AP->>DB: INSERT approval_status = pending、財布 = 金庫、年度 = 日付から決定
    Note over DB: 監査ログに INSERT を記録
    DB-->>LG: Realtime で一覧を更新
    opt 受付中のあいだ
        P->>AP: 編集・削除（本人のみ）
    end
    K->>LG: グループを選び「受付中」の行を探す
    alt 承認
        K->>LG: ✓ → 確認ダイアログ
        LG->>DB: pending → approved（承認者・承認日時を記録）
    else 却下
        K->>LG: ✕ → 確認ダイアログ
        LG->>DB: pending → rejected（理由は空）
    end
    Note over DB: 監査ログに UPDATE を記録
    opt その後の処理
        K->>LG: 「編集」から承認ステータスを直接変更（受付済・領収書受領済・処理済（確定）など）
    end
    P->>AP: 一覧の状態で結果を確認
```

ルール:

- 承認・却下できるのは管理者と会計だけです。自分の申請は誰も承認できません（管理者を含む）。過年度の取引を承認できるのは管理者だけです（`lib/roles/permissions.ts:127-142`）。
- 承認は「受付中」の行が他の操作で変わっていないことを条件に書き込みます。同時に操作された場合は「他の操作で内容が変更されたため更新できませんでした」になります（`app/actions.ts:445-468`）。
- 出納帳の予算残高と、予算管理の「支出額」「申請中」に反映されます（`app/(authenticated)/budget/page.tsx:229-236`）。

> **気づき（自動調査）:**
> - 承認者に新しい申請を知らせる仕組みや、グループ横断の承認待ち一覧がありません。
> - 却下理由を入力・表示できないため、申請者は却下の理由を画面で知ることができません（`components/approval-actions.tsx:54`）。
> - 「受付済」「領収書受領済」「処理済（確定）」「受領済」への変更は編集フォームでしかできず、どの順で使うかもコードでは決まっていません。**要確認**: 運用上の意味と順序。

> **UI/UX メモ:** （未記入）

### 経費（取引）のステータス遷移

`transactions.approval_status`（DB の ENUM `approval_status`）。表示名は `lib/status-display.ts:11-47`。

```mermaid
stateDiagram-v2
    state "受付中 (pending)" as pending
    state "承認済 (approved)" as approved
    state "却下 (rejected)" as rejected
    state "受付済 (accepted)" as accepted
    state "領収書受領済 (receipt_received)" as receipt_received
    state "処理済(確定) (refunded)" as refunded
    state "受領済 (received)" as received

    [*] --> pending : 申請者が登録（全員）
    [*] --> approved : 資金移動の登録（2 行とも作成時に承認）
    pending --> approved : 承認ボタン（会計・管理者、本人以外）
    pending --> rejected : 却下ボタン（会計・管理者、本人以外）
    pending --> [*] : 申請者本人が削除
    note right of accepted
        編集フォームの「承認ステータス」からは
        会計・管理者が 7 状態のどれにでも変更できる
        （会計は他人の取引・現年度のみ）。
        pending に戻すと承認者・承認日時・理由が消える。
    end note
```

- 編集フォームでの直接変更の書き込み内容: `lib/transaction-approval.ts:25-47`。
- 本人が編集・削除できるのは `pending` のあいだだけ（`lib/roles/permissions.ts:154-162`、`:186-194`）。会計・管理者はどの状態でも削除できる。
- 資金移動（`transaction_kind = 'transfer'`）は作成時に承認済みになり、その後は承認・編集・削除できない（`lib/roles/permissions.ts:133`、`:159`、`:191`）。

> **UI/UX メモ:** （未記入）

---

## 3. 支援金の申請 → 審査 → 領収書提出 → 受領

```mermaid
sequenceDiagram
    actor P as 申請者（全員）
    participant SP as 支援金申請 /subsidies
    participant DB as subsidy_items
    actor K as 会計・管理者
    participant SM as 支援金管理 /subsidies/manage
    participant LG as 出納帳 /ledger

    P->>SP: 「＋ 支援金申請」種別・期・経費種別・金額・申請理由・根拠書類（必須）
    SP->>DB: INSERT status = pending、年度 = 現在の年度
    opt 受付中のあいだ
        P->>SP: 全項目の編集・削除（本人のみ）
    end
    K->>SM: 状況で絞り込み
    K->>SM: 状況プルダウンを変更（即保存、例: 受付済 → 申請中）
    K->>SM: 「編集」で算定額・実経費額を入力
    K->>SM: 状況を「審査通過」に
    SM->>DB: status = approved
    DB-->>LG: 仮想行「[支援金収入]」「[支援金支出]」として表示
    P->>SP: 一覧の「編集」から領収書をアップロード
    Note over P,DB: 状態は approved のまま（自動では変わらない）
    K->>SM: 書類を確認し、状況を「領収書提出済」に
    K->>SM: 入金を確認し、状況を「受領済」に
    SM->>DB: status = paid
    DB-->>LG: 支援金収入の行が「処理済(確定)」表示に
```

根拠: 申請 `app/(authenticated)/subsidies/actions.ts:46-112`、申請者の編集 `:156-270`、状況変更 `app/(authenticated)/subsidies/manage/actions.ts:42-139`、出納帳への反映 `lib/ledger-data.ts:56-62`、`lib/ledger.ts:115-163`。

- 出納帳の仮想行: 実経費額（`actual_amount`）があれば支出行、算定額（`approved_amount`）があれば収入行を作ります。収入行の日付は受領日（`receipt_date`）、なければ申請日時です（`lib/ledger.ts:129-163`）。
- 「未執行」にすると、出納帳で紐づいている取引（`transactions.subsidy_item_id`）を物理削除します。関連取引がある場合は管理者だけが実行できます（`subsidies/manage/actions.ts:61-133`）。

> **気づき（自動調査）:**
> - 審査の各段階（受付済・申請中・審査通過）の意味と順序はコードで決まっておらず、どの状態からどの状態へも変更できます（`lib/validations.ts:109-122`）。**要確認**: 想定している運用の順序。下の状態遷移図の「推定の流れ」は表示名と説明文から推定したものです。
> - 申請者は「審査通過」になったことを通知で知る手段がなく、一覧の状態を見に行く必要があります。
> - 領収書提出後の状態変更が会計の手作業に依存しています。
> - 「審査通過」の表示名（「審査通過」か「承認済」か）は未決です（[`../project-status/roadmap.md`](../project-status/roadmap.md) の「決めてもらう必要があること」4）。

> **UI/UX メモ:** （未記入）

### 支援金のステータス遷移

`subsidy_items.status`（DB の ENUM `subsidy_status`）。表示名と説明は `lib/status-display.ts:49-100`。

コードが強制しているのは次の点だけです。

- 作成時は必ず `pending`（`subsidies/actions.ts:102`）。
- 申請者本人は `pending` のとき全項目の編集と削除ができ、`approved` のときは領収書の差し替えだけができる（`subsidies/actions.ts:205-226`、`:303-326`）。
- 会計・管理者は支援金管理で、`receipt_received` を除く 9 状態のどれにでも変更できる（`lib/validations.ts:109-122`）。

```mermaid
stateDiagram-v2
    state "受付中 (pending)" as pending
    state "受付済 (accounting_received)" as accounting_received
    state "申請中 (application_in_progress)" as application_in_progress
    state "審査通過 (approved)" as approved
    state "却下 (rejected)" as rejected
    state "申請拒否 (application_rejected)" as application_rejected
    state "領収書提出済 (receipt_submitted)" as receipt_submitted
    state "受領済 (paid)" as paid
    state "未執行 (unexecuted)" as unexecuted
    state "領収書受領済 (receipt_received)" as receipt_received

    [*] --> pending : 申請者が登録（根拠書類必須）
    pending --> [*] : 申請者本人が削除
    pending --> accounting_received : 推定の流れ
    accounting_received --> application_in_progress : 推定の流れ
    application_in_progress --> approved : 推定の流れ
    application_in_progress --> application_rejected : 推定の流れ
    pending --> rejected : 推定の流れ
    approved --> approved : 申請者が領収書をアップロード（状態は不変）
    approved --> receipt_submitted : 推定の流れ
    receipt_submitted --> paid : 推定の流れ
    approved --> unexecuted : 推定の流れ（関連取引を削除）
    note right of receipt_received
        DB の ENUM にはあるが、支援金管理からは保存できない。
        ホームの集計では「完了」に数えられる。
    end note
```

出納帳に仮想行として現れるのは `approved`・`receipt_submitted`・`paid` の 3 状態です（`lib/ledger-data.ts:61`）。

> **気づき（自動調査）:**
> - 「却下」と「申請拒否」の使い分けがコードからは分かりません。説明文は「申請が却下されました」と「申請内容の不備等により拒否されました」です（`lib/status-display.ts:65-79`）。**要確認**。
> - 「申請中」（`application_in_progress`）は大学への申請手続き中を指すと推定しますが、説明文は「申請の準備または確認が進行中です」です（`lib/status-display.ts:70-74`）。**要確認**。

> **UI/UX メモ:** （未記入）

---

## 4. 部全体会計と資金移動

部全体会計は `accounting_groups.type = 'club'` のグループ（seed では「部全体」）です。財布（`financial_accounts`）は「金庫」「銀行口座」の 2 つが migration で作られます（`supabase/seed.sql:5-8`）。

```mermaid
flowchart TD
    A[会計・管理者が出納帳で部全体会計を選ぶ] --> B{何を記録するか}
    B -->|財布間の移動<br>例: 銀行から金庫へ引き出し| C[「資金移動」ボタン]
    C --> D[日付・移動元・移動先・金額・摘要を入力]
    D --> E[RPC create_transfer が 2 行を承認済みで作成<br>監査ログも記録]
    B -->|通常の収入・支出| F[経費申請画面の「＋ 新規申請」で<br>会計グループに部全体会計を選ぶ]
    F --> G[財布は選べず金庫に記録される]
    G --> H[受付中で作成 → 別の会計・管理者が承認]
    I[部長・副部長] -->|閲覧のみ| J[部全体集計・財布別残高を確認]
```

根拠: `components/ledger-view.tsx:331-333`、`app/(authenticated)/ledger/actions.ts:65-111`、`app/actions.ts:276-295`、`supabase/migrations/20261025100000_auto_approve_transfers.sql`。

> **気づき（自動調査）:**
> - 通常の収入・支出を部全体会計に記録するとき、出納帳から離れて経費申請画面へ移る必要があります。
> - その際に財布を選べないため、銀行口座での入出金を通常取引として記録できません（`components/transaction-form.tsx:315`）。**要確認**。
> - 会計が 1 人だけの場合、自分で登録した部全体会計の取引を承認できる人は管理者だけになります（自己承認の禁止、`lib/roles/permissions.ts:136`）。

> **UI/UX メモ:** （未記入）

---

## 5. 年度の切り替えと予算の準備

```mermaid
sequenceDiagram
    actor K as 会計・管理者
    participant BG as 予算管理 /budget
    participant FY as fiscal_years / budgets
    participant EF as Edge Function update-fiscal-year
    actor ALL as 全員

    K->>BG: 「新規年度の予算設定」年度・各グループの予算額と繰入金
    BG->>FY: 年度を is_current = false で作成、予算額か繰入金が 0 より大きいグループだけ予算行を作成
    Note over EF: 毎年 4/1 0:00 JST に pg_cron が起動
    EF->>FY: 新年度の行があれば is_current を切り替え、なければスキップ
    ALL->>ALL: 出納帳・支援金管理・予算管理の既定表示が新年度に
    Note over K,ALL: 旧年度は管理者以外は閲覧のみになる
    opt 年度途中
        K->>BG: 「予算額の更新」「会計グループを追加」「有効/無効切り替え」
    end
```

根拠: `app/(authenticated)/budget/actions.ts:131-199`、`supabase/functions/update-fiscal-year/index.ts:46-110`、`supabase/migrations/20260401023041_schedule_update_fiscal_year.sql`。

- 経費は日付から会計年度が決まります。日付に該当する年度の行がないと「会計年度の取得に失敗しました」で登録できません（`app/actions.ts:261-272`）。
- 支援金は日付に関係なく「現在の年度」で登録されます（`app/(authenticated)/subsidies/actions.ts:79-85`）。

> **気づき（自動調査）:**
> - 新年度の行を 3 月中に作り忘れると自動切り替えがスキップされますが、画面上の案内も失敗の通知もありません。
> - 4 月の日付の経費は、新年度の行ができるまで登録できません。
> - 年度をまたぐ前後で、経費（日付で決定）と支援金（現在の年度で決定）の年度の決まり方が違います。

> **UI/UX メモ:** （未記入）

---

## 6. 部員のライフサイクルと役職

```mermaid
stateDiagram-v2
    state "仮部員" as provisional
    state "部員（役職なし・または役職あり）" as member
    state "OB・OG（学年 0）" as alumni
    state "削除済み（ログイン停止）" as deleted

    [*] --> provisional : 部員追加（管理者・会計・部長・副部長）
    provisional --> member : 編集で「仮部員」を外す・役職を付ける
    member --> member : 役職の付け替え（保護された役職は管理者のみ）
    provisional --> alumni : 退部処理
    member --> alumni : 退部処理（保護された役職を持つ人は管理者のみ）
    provisional --> deleted : 削除
    member --> deleted : 削除
    alumni --> deleted : 削除
```

- 保護された役職: 管理者・会計・部長・副部長・グループ所属ロール、および `type` が `general` でない役職（`lib/roles/assignment.ts:1-33`）。
- 退部処理は学年を 0 にし、他の役職を外して「OB・OG」を付けます。元に戻す画面はありません（`app/(authenticated)/members/manage/actions.ts:311-412`）。
- 削除は論理削除で、ログインを停止します。取引・変更履歴と氏名は残ります（`actions.ts:414-461`）。
- 本人ができる変更はパスワードとテーマだけです（`/settings`）。

> **気づき（自動調査）:**
> - 役職交代（会計・部長・副部長の引き継ぎ）は管理者しか行えません。管理者が不在だと引き継げません（`lib/roles/assignment.ts:55-62`）。

> **UI/UX メモ:** （未記入）

---

## 7. 変更履歴（監査ログ）に残る操作

会計・管理者は `/audit-logs` で次の操作の履歴を確認できます。コード上で記録しているのは次の箇所です（`grep` で確認した範囲）。

| 操作 | 記録する場所 |
| --- | --- |
| 経費の登録・承認・却下・編集 | `app/actions.ts:340`、`:471`、`:708`、`:773` |
| 経費の削除（物理削除） | DB トリガー `audit_deleted_transaction`（`supabase/migrations/20261025121000_preserve_deleted_receipt_evidence.sql:16`） |
| 資金移動の登録 | RPC `create_transfer`（`supabase/migrations/20261025100000_auto_approve_transfers.sql`） |
| 支援金の状況変更・編集・削除（支援金管理） | `app/(authenticated)/subsidies/manage/actions.ts:100`、`:229`、`:274` |
| 支援金の物理削除（申請者本人） | DB トリガー `audit_deleted_subsidy_item`（同上 migration `:19`） |
| 部員の削除 | RPC（`supabase/migrations/20261025120000_soft_delete_member_rpc.sql`） |

> **気づき（自動調査）:**
> - 変更履歴の「対象」には予算・会計グループ・会計年度・役職・役職割当も選べます（`lib/audit-log-display.ts:6-15`）が、これらの変更を記録するコードは上の範囲では見当たりません。部員の追加・編集・退部、申請者による支援金の登録・編集も記録していないようです。**要確認**。

> **UI/UX メモ:** （未記入）
