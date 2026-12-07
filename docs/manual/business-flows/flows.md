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
    S->>A: ユーザー作成（メール = 学籍番号@ed.tus.ac.jp、初期パスワード = 学籍番号から算出、変更強制フラグ + 期限 14 日）
    S->>S: profiles を作成、「仮部員」役職を付与
    S-->>UI: 初期パスワード・有効期限
    UI-->>M: ダイアログに表示（閉じるまで消えない。コピー可）
    M-->>N: 初期パスワードを口頭などで伝える
    N->>L: 学籍番号 + パスワード
    alt 有効期限内
        L-->>N: 設定 /settings へ（変更するまで他の画面は開けない）
        N->>N: 設定でパスワード変更（必須）
        N-->>N: フラグが消え、ホーム / へ
    else 有効期限切れ
        L-->>N: 「初期パスワードの有効期限が切れています…」（ログインできない）
        N-->>M: パスワードの再発行を依頼（管理者が PWリセット、期限 7 日）
    end
```

根拠: `app/(authenticated)/members/manage/actions.ts` の `addMember`、`lib/account.ts:31-43`、`lib/password-policy.ts`、`app/login/actions.ts`、`proxy.ts`、`app/(authenticated)/settings/actions.ts`。

> **気づき（自動調査）:**
> - 権限者が初期パスワードを本人へ伝える手段はシステムの外にあります。ダイアログを閉じると再表示できません（`_components/password-reveal-dialog.tsx`）。
> - 初期パスワードは学籍番号から計算できます（`lib/account.ts:31-34`）。初回ログイン時の変更強制と有効期限（14 日）で、使える期間を限っています。期限の確認はアプリ側だけで、Supabase Auth の API を直接呼ぶ使い方までは止められません。
> - 「仮部員」の役職行が DB にないと、付与は黙って省かれます（`actions.ts:188-197`）。本番 DB には「仮部員」「OB・OG」の行があることを確認済みです（2026-12-03）。migration と `supabase/seed.sql` にはないため、ローカル環境では省かれます。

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
    opt 会計・管理者
        P->>AP: 有効な財布を選択
    end
    AP->>DB: INSERT approval_status = pending、指定財布または既定の金庫、年度 = 日付から決定
    Note over DB: 監査ログに INSERT を記録
    DB-->>LG: Realtime で一覧を更新
    opt 受付中のあいだ
        P->>AP: 編集・削除（本人のみ。編集時は保存済み財布を保持）
    end
    opt 会計・管理者が内容を訂正
        K->>LG: 「編集」から有効な財布を選んで保存
        LG->>DB: 条件付き UPDATE。財布変更を監査
    end
    K->>LG: グループを選び「受付中」の行を探す
    alt 承認
        K->>LG: ✓ → 確認ダイアログで有効な財布を選択
        LG->>DB: pending → approved と財布を同一 UPDATE（承認者・承認日時も記録）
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
- 承認は「受付中」の行が他の操作で変わっていないことを条件に書き込みます。同時に操作された場合は「他の操作で内容が変更されたため更新できませんでした」になります（`app/actions.ts:446-469`）。
- 財布を選択できるのは会計・管理者だけです。申請者の編集では会計が設定した財布を保持します。財布変更先は有効な財布に限り、無効な財布は既存値として内容編集で保持できますが、承認前には有効な財布へ置き換えます。会計の新規割当・変更は現年度に限り、過年度・年度不明は管理者のみです。
- 財布別残高の対象期間・集計定義は Issue #67 で検討中です。この説明は累積残高を意味しません。財布マスタ管理 UI は Issue #81 の対象です。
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

支援金のステータスの意味と順序は、2026-12-03 にユーザーが確認した仕様です（[支援金のステータス遷移](#支援金のステータス遷移)）。下の図は仕様どおりの流れを示します。現在のコードとの違いは [現状との差異](#現状との差異) にまとめています。

```mermaid
sequenceDiagram
    actor P as 申請者（全員）
    participant SP as 支援金申請 /subsidies
    participant DB as subsidy_items
    actor K as 会計・管理者
    participant SM as 支援金管理 /subsidies/manage
    actor U as 支援課（大学）

    P->>SP: 「＋ 支援金申請」種別・期・経費種別・金額・申請理由・根拠書類（必須）
    SP->>DB: INSERT status = pending（受付中）、年度 = 現在の年度
    opt 受付中のあいだ
        P->>SP: 全項目の編集・削除（本人のみ）
    end
    K->>SM: 申請を受理し、状況を「受付済」に（以後、申請者は編集できない）
    alt 支援課へ出せないと判断
        K->>SM: 状況を「却下」に（終了）
    else 支援課へ申請する
        K->>U: 支援課へ申請
        K->>SM: 状況を「申請中」に
        alt 支援課が拒否
            U-->>K: 拒否
            K->>SM: 状況を「申請拒否」に（終了）
        else 支援課が承認
            U-->>K: 審査通過と算定額の通知
            K->>SM: 算定額を入力し、状況を「審査通過」に
            P->>SP: 領収書のアップロードと備考の編集（この状態のときだけ）
            K->>SM: 領収書を確認し、状況を「領収書受領済」に
            K->>U: 領収書を提出し、算定額の支払いを請求
            K->>SM: 状況を「領収書提出済」に
            U-->>K: 算定額の支払い
            K->>SM: 状況を「受領済」に（正常終了）
        end
    end
    Note over K,SM: 審査通過・領収書受領済・領収書提出済のあいだに<br>領収書が間に合わない・足りない場合は「未執行」（終了）。<br>購入は元の会計グループの出納帳に残す（部費で賄うことがある）
```

現在のコードの根拠: 申請 `app/(authenticated)/subsidies/actions.ts:46-112`、申請者の編集 `:156-270`、状況変更 `app/(authenticated)/subsidies/manage/actions.ts` と RPC `supabase/migrations/20261208120000_subsidy_pr2_status_rpc.sql`、出納帳への反映 `lib/ledger-data.ts:60-86`（支援金と紐づけの読み込み）、`lib/ledger-subsidy.ts:115-155`（仮想行の生成）、予算の集計 `supabase/migrations/20261208110000_subsidy_pr4_budget_usage_dual_mode.sql:31-84`。

- 出納帳の仮想行（従来方式の申請項目）: 状況が `approved`・`receipt_received`・`receipt_submitted`・`paid` のとき、実経費額（`actual_amount`）があれば支出行、算定額（`approved_amount`）があれば収入行を作ります。収入行の日付は受領日（`receipt_date`）、なければ申請日時です（`lib/ledger-subsidy.ts:59-108`）。予算管理の集計（`get_budget_usage`）も同じ規則です。
- 「未執行」（`unexecuted`）の申請項目は、実経費額が 0 より大きいときだけ、その額を班の支出として 1 行計上します。収入行は作りません。年度の区別はなく、過去の年度にも同じ規則を使います。摘要は `[未執行] {品名}`、備考は「支援金の対象外（未執行）。購入額を班の支出として計上」、バッジは「支援金対象外（未執行）」、状態欄は「未執行」です。この行は表示だけで、承認の操作はできません。実経費額が 0 か未入力なら行は出ません（#90・PR4）。
- 「未執行」にしても、紐づく取引は削除しません。ステータスだけが変わり、購入の取引は元の会計グループの出納帳に残ります（#122 で修正済み）。
- 会計・管理者が状態を選ぶと、画面は `set_subsidy_status` RPC の dry-run で変更可否・理由・台帳への影響を確認します。実行時にも現在の状態と `version` を再検証し、確認後にデータが変わっていた場合は更新せず再読み込みを求めます。状態は RPC だけが変更し、実際の変更と理由は監査ログに記録します（#90・PR2）。
- 申請者・部長・副部長・一般部員・Tier 7 は状態を変更できません。会計は現年度だけ、管理者は過年度も変更できますが、過年度の実変更には理由が必要です。初回パスワード変更中の利用者も拒否されます。
- 遷移表にない却下、支援金を受領済にする操作（領収書提出済 → 受領済を除く）、受領済からの再開は実行できません。状態変更では取引を追加・変更・削除しません。警告付きの戻し操作でも取引はそのまま残ります。購入連携済みの申請は同じ状態への再確認だけができ、それ以外の変更は後続の購入・入金処理が整うまで保留です。機能フラグ `subsidy_linked_ledger_enabled` は `false` のままです。
- 「領収書受領済」「領収書提出済」へ進めるには領収書と 0 円より大きい実経費額が必要です。「審査通過」には算定額が必要です。「未執行」、警告付きの遷移、却下には理由を入力します。変更後も算定額・実経費額・領収書は保持されます。
- 各ステータスの意味は、支援金の申請画面（一覧・新規申請フォーム）と支援金管理画面の「ステータスの見方」で確認できます。プルダウンの並びも、上の表の順（流れの順）です。

> **気づき（自動調査）:**
> - 申請者は「審査通過」になったことを通知で知る手段がなく、一覧の状態を見に行く必要があります。
> - 申請者が領収書をアップロードしても状態は変わらず、会計への通知もありません。会計は一覧で書類の有無を見て「領収書受領済」にする必要があります。
> - 「審査通過」の表示名は、確認済みの仕様でも「審査通過」です。[`../project-status/roadmap.md`](../project-status/roadmap.md) の「決めてもらう必要があること」4 はこれで解決したと考えられますが、ロードマップ側はまだ更新していません。

> **UI/UX メモ:** （未記入）

### 状況変更の確認と制限（#90・PR2）

- 状態変更は `set_subsidy_status` RPC に集約し、選択時の dry-run と実行時の両方で権限・年度・現在状態・`version` を検証します。プレビューを表示した後に入力を変えると、もう一度確認が必要です。
- 通常の遷移は確認して実行できます。逆戻りなどの警告付き遷移は理由が必須で、従来方式の支援金集計が変わる可能性を表示します。警告は取引が変わらないことを意味せず、出納帳の仮想行は状態に応じて再計算されます。
- 支援金の `version` は項目の実質的な更新ごとに 1 増えます。dry-run 後に別の編集が入ると実行は競合として拒否されるため、最新状態を読み直して確認し直します。
- Data API からの状態の直接変更は拒否されます。一般的な申請メタデータ・領収書の編集は既存の認可を保ちます。
- 紐づけ方式の項目は状態変更できません（同じ状態の no-op を除く）。購入・申請提出・入金を扱う後続 PR が完了するまで、`subsidy_linked_ledger_enabled` は `false` です。

### 支援金のステータス遷移

`subsidy_items.status`（DB の ENUM `subsidy_status`）。表示名と説明文は `lib/status-display.ts` の `SUBSIDY_STATUS_DISPLAY`、ENUM の定義は `lib/database.types.ts:393`。仕様（2026-12-03 確認）の 10 状態と ENUM の 10 値は 1 対 1 で対応しており、過不足はありません。

| 順 | 表示名 | ENUM 値 | 意味（仕様） | 変更する人 | 申請者の編集（仕様） |
| --- | --- | --- | --- | --- | --- |
| 1 | 受付中 | `pending` | 申請を受け付けている | 申請者（登録時に自動） | 全項目を自由に編集できる |
| 2 | 受付済 | `accounting_received` | 会計が申請を受理した | 会計 | 不可 |
| 3 | 却下 | `rejected` | 会計が支援課へ出せないと判断した。**終了** | 会計 | 不可 |
| 4 | 申請中 | `application_in_progress` | 支援課へ申請している | 会計 | 不可 |
| 5 | 申請拒否 | `application_rejected` | 支援課が拒否した。**終了** | 会計 | 不可 |
| 6 | 審査通過 | `approved` | 支援課が承認し、算定額が通知された | 会計（算定額も入力） | 領収書のアップロードと備考の編集だけ |
| 7 | 領収書受領済 | `receipt_received` | 申請者が上げた領収書を会計が確認した | 会計 | 不可 |
| 8 | 領収書提出済 | `receipt_submitted` | 算定額の支払いを求めて支援課へ領収書を提出した | 会計 | 不可 |
| 9 | 未執行 | `unexecuted` | 領収書がない・足りず、算定額を受け取れない。支援金の枠組みから外れるだけで、購入は元の会計グループの出納帳に記録する（部費で賄うことがある）。**終了** | 会計 | 不可 |
| 10 | 受領済 | `paid` | 支援課から支援金を受け取った。**正常終了** | 会計 | 不可 |

```mermaid
stateDiagram-v2
    state "受付中 (pending)" as pending
    state "受付済 (accounting_received)" as accounting_received
    state "却下 (rejected)" as rejected
    state "申請中 (application_in_progress)" as application_in_progress
    state "申請拒否 (application_rejected)" as application_rejected
    state "審査通過 (approved)" as approved
    state "領収書受領済 (receipt_received)" as receipt_received
    state "領収書提出済 (receipt_submitted)" as receipt_submitted
    state "未執行 (unexecuted)" as unexecuted
    state "受領済 (paid)" as paid

    [*] --> pending : 申請者が登録（根拠書類必須）
    pending --> accounting_received : 会計が受理
    accounting_received --> rejected : 会計が支援課へ出せないと判断
    accounting_received --> application_in_progress : 会計が支援課へ申請
    application_in_progress --> application_rejected : 支援課が拒否
    application_in_progress --> approved : 支援課が承認・算定額を通知
    approved --> receipt_received : 会計が領収書を確認
    receipt_received --> receipt_submitted : 会計が支援課へ領収書を提出
    receipt_submitted --> paid : 支援課から受領
    approved --> unexecuted : 領収書なし・不足
    receipt_received --> unexecuted : 領収書なし・不足
    receipt_submitted --> unexecuted : 領収書なし・不足
    rejected --> [*]
    application_rejected --> [*]
    unexecuted --> [*]
    paid --> [*]
```

追加で決まった点（2026-12-03 ユーザー確認）:

- 「却下」にできるのは「受付済」からだけです。「受付中」から直接は却下できません。
- 会計と管理者は、戻す方向も含めてステータスを自由に変更できます。変更前には必ず確認のポップアップを出します。変更によって出納帳の取引と食い違いが出そうな場合は、実装前にユーザーと相談します。
- 申請者は「受付中」のあいだ、自分の申請を削除できます（現在の動作を残す）。
- 取引の財布（金庫／口座）を選べるのは会計と管理者だけです。

支援金と出納帳の関係（2026-12-03 決定。設計: `.claude/docs/plans/subsidy-ledger-design.md`、#90）:

実装状況: PR4 で土台を入れました。申請項目と実際の取引を結ぶ紐づけ表（`subsidy_item_links`）、紐づいた取引を直接編集・削除させない DB のガード、従来方式（仮想行）と新方式（紐づけ）の両方に対応した集計です。新方式は機能フラグ `subsidy_linked_ledger_enabled` で切り替えますが、現在はオフで、新しい申請項目もすべて従来方式で登録されます。「購入を記録」など下の操作は、PR5 以降で実装します。

- 支援金で買ったものは、通常の経費申請で実際の取引として記録します。審査通過した申請項目の「購入を記録」から、内容が入った経費申請フォームを開きます。領収書1枚につき経費申請1件です。
- 1枚の領収書を複数の申請項目に割り当てられます。どの項目にも割り当てない残りは部費の支出になります（1枚の領収書に複数項目や対象外の品物が混ざることは、ときどきあります）。
- 支援課から受け取る額は算定額です。ただし実際の購入額が申請額より小さいときは、その割合で算定額を減らします（算定額 × 実購入額 ÷ 申請額）。大きいときは当初の算定額のままです。分割入金にも対応します。端数の扱いは未定です。
- 支援課からの入金は、受け取った時点で収入の取引として記録します（既定の財布は口座）。会計か管理者のうち誰か1人が確認すれば確定です。受け取るまでの算定額は予算残高に含めず、「受領見込み」として別に表示します。
- 「未執行」にしてもステータスが変わるだけで、購入の取引は元の班の出納帳に残ります。
- 「購入を記録」を使えるのは申請者本人です。会計と管理者はいつでも使えます。購入日が別の年度でも結びつけられます。
- 受領済から戻しても記録済みの入金は残し、大学への返金は別の操作として扱います。領収書受領済のあとに領収書を追加するときは、いったん審査通過に戻します。
- 既存データは、過去の年度は今のまま残し、今年度の分は変換後の見え方を確認してから1件ずつ変換します。

### 現状との差異

2026-12-07 時点のコードと上の仕様の違いです。2026-12-03 時点で挙げた 10 件のうち、PR1（#122）・#84・PR4（#90）で 9 件を解消し、1 件が残っています。残る 1 件は #90 の PR5 で扱います。

**残っている差異**

| # | 差異 | 根拠 | 重要度 |
| --- | --- | --- | --- |
| 1 | 紐づけ表は PR4 で用意済みですが、支援金で買ったものを経費申請として記録する経路（「購入を記録」）がまだありません。出納帳上の支援金は、今も従来方式の仮想行だけです | `lib/ledger-subsidy.ts:115-155`、`supabase/migrations/20261208100000_subsidy_pr4_link_foundation.sql`（紐づけ表）。経路は PR5 で実装予定 | 中 |

**解消した差異**

| 差異（2026-12-03 時点） | 解消した PR |
| --- | --- |
| 「領収書受領済」を保存できず、ENUM・入力チェック・表示の定義がそろっていなかった | PR1（#122）。10 状態を ENUM・入力チェック・表示でそろえ、テストで同期を確認します |
| 「未執行」にすると紐づく取引を物理削除していた | PR1（#122）。取引は削除せず、ステータスだけを変えます |
| 出納帳と予算の集計に出るのが `approved`・`receipt_submitted`・`paid` だけで、「領収書受領済」の間は一時的に消え、「未執行」にすると支出も消えていた | PR1（#122）で「領収書受領済」を集計に戻し、PR4（#90）で「未執行」の実経費額を班の支出として計上するようにしました |
| ステータスを確認なしで即保存していた。「却下」を「受付済」以外からも選べた | PR1（#122）。変更前に必ず確認ダイアログを出し、「却下」は「受付済」からだけ選べます。サーバー側も同じ制限です |
| 「審査通過」のとき、申請者は領収書しか変更できず備考を編集できなかった | PR1（#122）。申請者の編集範囲を仕様どおりに絞りました（受付中は全項目、審査通過は領収書と備考だけ） |
| （上の行の続き）「却下」を「受付済」からしか行えない制限が、DB では守られていなかった | 本 PR（#84）。DB のトリガーでも、会計・管理者の「却下」を「受付済」からだけに制限します |
| 説明文が仕様と合わず、プルダウンの並びも流れの順でなかった | 本 PR（#84）。説明文を仕様に合わせて書き直し、並びを流れの順にしました。申請画面と管理画面に「ステータスの見方」を追加しました |
| ホームの集計の「申請中」「完了」が仕様の状態と合っていなかった | 本 PR（#84）。支援金の「申請中」は終了していない 6 状態、「完了」は終了した 4 状態（受領済・却下・申請拒否・未執行）を数えます |
| 支援金申請画面の集計カードとサイドバーが、受付中の件数を「申請中」と呼んでいた | 本 PR（#84）。「受付中」に直しました |
| RLS が申請者本人に「申請拒否」の申請の更新を許していた | PR1（#122・#92）。申請者が更新できるのは受付中と審査通過の申請だけになり、DB のガードでも拒否します |

会計・管理者は「却下」以外のステータスへ、逆戻りや終了状態からの再開も含めて自由に変更できます。これは 2026-12-03 に決めた仕様どおりの動きで、差異ではありません。誤操作は、変更前の確認ダイアログと監査ログで扱います。

一致している点: 申請者が全項目を編集できるのは受付中だけ、領収書のアップロードと備考の編集ができるのは審査通過のときだけです（`subsidies/actions.ts`）。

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
    F --> G{登録者}
    G -->|申請者| H[有効な既定の金庫に記録]
    G -->|会計・管理者| I[有効な財布を選択]
    H --> J[受付中で作成 → 別の会計・管理者が承認]
    I --> J
    K[部長・副部長] -->|閲覧のみ| L[部全体集計を確認]
```

根拠: `components/ledger-view.tsx:331-333`、`app/(authenticated)/ledger/actions.ts:65-111`、`app/actions.ts:277-296`、`supabase/migrations/20261025100000_auto_approve_transfers.sql`。

> **気づき（自動調査）:**
> - 通常の収入・支出を部全体会計に記録するとき、出納帳から離れて経費申請画面へ移る必要があります。
> - 財布を選択できるのは会計・管理者だけです。申請者は既定の金庫で登録し、編集時には既に設定された財布を保持します。
> - 会計が 1 人だけの場合、自分で登録した部全体会計の取引を承認できる人は管理者だけになります（自己承認の禁止、`lib/roles/permissions.ts:136`）。

> **UI/UX メモ:** （未記入）

---

## 5. 年度の切り替えと予算の準備

```mermaid
sequenceDiagram
    actor K as 会計・管理者
    participant BG as 予算管理 /budget
    participant FY as fiscal_years / budgets
    participant CR as pg_cron / private.rollover_fiscal_year
    actor ALL as 全員

    K->>BG: 「新規年度の予算設定」年度・各グループの予算額と繰入金
    BG->>FY: 年度を is_current = false で作成、予算額か繰入金が 0 より大きいグループだけ予算行を作成
    Note over CR: 毎年 4/1 0:00 JST に起動
    CR->>FY: 新年度の行があれば is_current を切り替え、なければ cron 実行がエラー
    ALL->>ALL: 出納帳・支援金管理・予算管理の既定表示が新年度に
    Note over K,ALL: 旧年度は管理者以外は閲覧のみになる
    opt 年度途中
        K->>BG: 「予算額の更新」「会計グループを追加」「有効/無効切り替え」
    end
```

根拠: `app/(authenticated)/budget/actions.ts:131-199`、`supabase/migrations/20261204150000_expand_trusted_audit_coverage.sql`、`supabase/migrations/20261204151000_reschedule_fiscal_year_cron.sql`。

- 経費は日付から会計年度が決まります。日付に該当する年度の行がないと「会計年度の取得に失敗しました」で登録できません（`app/actions.ts:262-273`）。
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
- 退部処理は学年を 0 にし、他の役職を外して「OB・OG」を付けます。元に戻す画面はありません（`app/(authenticated)/members/manage/actions.ts:327-428`）。
- 削除は論理削除で、ログインを停止します。取引・変更履歴と氏名は残ります（`actions.ts:430-477`）。
- 本人ができる変更はパスワードとテーマだけです（`/settings`）。

> **気づき（自動調査）:**
> - 役職交代（会計・部長・副部長の引き継ぎ）は管理者しか行えません。管理者が不在だと引き継げません（`lib/roles/assignment.ts:55-62`）。

> **UI/UX メモ:** （未記入）

---

## 7. 変更履歴（監査ログ）に残る操作

会計・管理者は `/audit-logs` で次の操作の履歴を確認できます。コード上で記録しているのは次の箇所です（`grep` で確認した範囲）。

| 操作 | 記録する場所 |
| --- | --- |
| 経費の登録・承認・却下・編集 | `app/actions.ts:341`、`:472`、`:709`、`:774` |
| 経費の削除（物理削除） | DB トリガー `audit_deleted_transaction`（`supabase/migrations/20261025121000_preserve_deleted_receipt_evidence.sql:16`） |
| 資金移動の登録 | RPC `create_transfer`（`supabase/migrations/20261025100000_auto_approve_transfers.sql`） |
| 支援金の状況変更・編集・削除（支援金管理） | `app/(authenticated)/subsidies/manage/actions.ts:100`、`:229`、`:274` |
| 支援金の物理削除（申請者本人） | DB トリガー `audit_deleted_subsidy_item`（同上 migration `:19`） |
| 部員の削除 | RPC（`supabase/migrations/20261025120000_soft_delete_member_rpc.sql`） |

> **気づき（自動調査）:**
> - 変更履歴の「対象」には予算・会計グループ・会計年度・役職・役職割当も選べます（`lib/audit-log-display.ts:6-15`）が、これらの変更を記録するコードは上の範囲では見当たりません。部員の追加・編集・退部、申請者による支援金の登録・編集も記録していないようです。**要確認**。

> **UI/UX メモ:** （未記入）
