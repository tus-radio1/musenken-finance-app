# 支援金のステージング移行リハーサル

## 目的

本番の切替前に、ステージングでフラグを有効にし、旧方式から新方式への移行を画面で練習します。8a のDB変更と8bの画面がステージングに反映済みであることを前提にします。

**対象はステージングだけです。本番ではこのSQLを実行しないでください。** seed SQL は会計プロフィール、部全体グループ、2026年度、初期フラグ、既存件数を照合し、条件が合わない接続先では例外を出して中止します。この照合は誤操作を防ぐための追加確認です。SQL Editor の接続先がステージングであることも実行前に確認してください。

## 事前確認

- 画面は Vercel Preview の develop 用 URL（`https://musenken-finance-app-git-develop-musenken-finance-app.vercel.app`）で開きます。Preview は Vercel Authentication で保護されているため、最初に Vercel のログイン画面が出ます。チームに所属する Vercel アカウントでログインしてから、アプリのログイン画面に進みます。
- アプリには、ステージングの管理者アカウント（`Staging Admin`）でログインします。管理者は会計と同じく移行画面を使えます。seed SQL の会計プロフィール（`9701edd2-…`）は取引の記録に使う会計システムユーザーで、ログインできません。
- 管理者アカウントのパスワードがわからない場合は、ステージングの Supabase Dashboard（Authentication > Users）で再設定します。
- ステージングのDBが `20261209100000` まで適用済みで、フラグが `false` であることを確認します。
- ステージングの SQL Editor を開きます。以下のseed SQLは `postgres` で直接INSERTします。
- 既存の支援金品目が10件以上ある環境ではseed SQLは実行できません。条件に迷ったら先に止め、接続先を確認してください。

## 手順1：リハーサルデータを一度だけ登録

次のSQLをステージングのSQL Editorで一度だけ実行します。成功すると合計8件の支援金品目と2件の経費申請が登録されます。2回目の実行は `[リハーサル]` 品目を検出して拒否されます。

このSQLは設定値を一時テーブル（`COMMIT` で自動的に消えます）に置きます。SQL Editor が「RLS が無効なテーブルを作る」と警告した場合は、RLS を有効にせずに実行してください（Run without RLS）。RLS を有効にする選択をすると、`COMMIT` の後に追加の文が実行され、`relation "pr8_rehearsal_config" does not exist` というエラーが出ます。その場合も登録自体は完了しているので、再実行はしません。

```sql
BEGIN;

-- 接続先ごとのIDとリハーサル行のIDはここだけで管理する。
-- ステージングで実行するときは下記のIDを変更しない。
CREATE TEMP TABLE pr8_rehearsal_config (
  key text PRIMARY KEY,
  uuid_value uuid,
  integer_value integer
) ON COMMIT DROP;

INSERT INTO pg_temp.pr8_rehearsal_config (key, uuid_value, integer_value) VALUES
  ('accounting_profile', '9701edd2-bd9d-4d57-9dd6-7235686103bf', NULL),
  ('accounting_group',   '6bcc06ee-8280-4dd1-9fa9-47a153501f8f', NULL),
  ('cash_account',       '15ece7e3-fc6e-435f-afff-1f8c77136fe2', NULL),
  ('fiscal_year',        NULL, 2026),
  ('item_pending',       '8c800000-0000-4000-8000-000000000001', NULL),
  ('item_approved',      '8c800000-0000-4000-8000-000000000002', NULL),
  ('item_shared_kit',    '8c800000-0000-4000-8000-000000000003', NULL),
  ('item_shared_servo',  '8c800000-0000-4000-8000-000000000004', NULL),
  ('item_shared_radio',  '8c800000-0000-4000-8000-000000000005', NULL),
  ('item_unexecuted_tx', '8c800000-0000-4000-8000-000000000006', NULL),
  ('item_unexecuted_no_tx','8c800000-0000-4000-8000-000000000007', NULL),
  ('item_paid',          '8c800000-0000-4000-8000-000000000008', NULL),
  ('transaction_shared','8c810000-0000-4000-8000-000000000001', NULL),
  ('transaction_unexecuted','8c810000-0000-4000-8000-000000000002', NULL);

DO $guard$
DECLARE
  v_accounting_profile uuid;
  v_accounting_group uuid;
  v_cash_account uuid;
  v_fiscal_year integer;
  v_item_count bigint;
  v_transaction_count bigint;
BEGIN
  SELECT uuid_value INTO STRICT v_accounting_profile FROM pg_temp.pr8_rehearsal_config WHERE key = 'accounting_profile';
  SELECT uuid_value INTO STRICT v_accounting_group FROM pg_temp.pr8_rehearsal_config WHERE key = 'accounting_group';
  SELECT uuid_value INTO STRICT v_cash_account FROM pg_temp.pr8_rehearsal_config WHERE key = 'cash_account';
  SELECT integer_value INTO STRICT v_fiscal_year FROM pg_temp.pr8_rehearsal_config WHERE key = 'fiscal_year';
  SELECT count(*) INTO v_item_count FROM public.subsidy_items;
  SELECT count(*) INTO v_transaction_count FROM public.transactions;

  IF v_item_count >= 10 OR v_transaction_count >= 10
    OR NOT EXISTS (
      SELECT 1 FROM public.profiles AS p
      JOIN public.user_roles AS ur ON ur.user_id = p.id
      JOIN public.roles AS r ON r.id = ur.role_id
      WHERE p.id = v_accounting_profile AND p.deleted_at IS NULL AND r.name = '会計'
    )
    OR NOT EXISTS (
      SELECT 1 FROM public.accounting_groups AS ag
      WHERE ag.id = v_accounting_group AND ag.name = '部全体' AND ag.is_active IS TRUE
    )
    OR NOT EXISTS (
      SELECT 1 FROM public.financial_accounts AS fa
      WHERE fa.id = v_cash_account AND fa.name = '金庫' AND fa.type = 'cash' AND fa.is_active IS TRUE
    )
    OR NOT EXISTS (
      SELECT 1 FROM public.fiscal_years AS fy
      WHERE fy.year = v_fiscal_year AND fy.is_current IS TRUE
    )
    OR NOT EXISTS (
      SELECT 1 FROM public.system_config AS sc
      WHERE sc.key = 'subsidy_linked_ledger_enabled' AND sc.value = 'false'
    )
  THEN
    RAISE EXCEPTION 'PR8 rehearsal seed refused: staging fingerprint or initial-state check failed';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.subsidy_items
    WHERE left(name, char_length('[リハーサル]')) = '[リハーサル]'
  ) THEN
    RAISE EXCEPTION 'PR8 rehearsal seed refused: [リハーサル] items already exist';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.subsidy_items AS si
    WHERE si.id IN (SELECT uuid_value FROM pg_temp.pr8_rehearsal_config WHERE key LIKE 'item_%')
  ) OR EXISTS (
    SELECT 1 FROM public.transactions AS t
    WHERE t.id IN (SELECT uuid_value FROM pg_temp.pr8_rehearsal_config WHERE key LIKE 'transaction_%')
  ) THEN
    RAISE EXCEPTION 'PR8 rehearsal seed refused: a fixture ID is already in use';
  END IF;
END;
$guard$;

INSERT INTO public.subsidy_items (
  id, category, term, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, approved_amount, actual_amount, status, justification, date
)
SELECT
  (SELECT uuid_value FROM pg_temp.pr8_rehearsal_config WHERE key = v.id_key),
  'activity', 1, 'equipment',
  (SELECT uuid_value FROM pg_temp.pr8_rehearsal_config WHERE key = 'accounting_group'),
  (SELECT uuid_value FROM pg_temp.pr8_rehearsal_config WHERE key = 'accounting_profile'),
  (SELECT integer_value FROM pg_temp.pr8_rehearsal_config WHERE key = 'fiscal_year'),
  v.name, v.requested_amount, v.approved_amount, v.actual_amount,
  v.status, '8c staging rehearsal fixture', DATE '2026-06-01'
FROM (VALUES
  ('item_pending', '[リハーサル] 受付中・購入なし', 10000, NULL::integer, 0, 'pending'::public.subsidy_status),
  ('item_approved', '[リハーサル] 審査通過・購入前', 10000, 10000, 0, 'approved'::public.subsidy_status),
  ('item_shared_kit', '[リハーサル] KHR-3HV 組立キット', 136400, 136400, 0, 'approved'::public.subsidy_status),
  ('item_shared_servo', '[リハーサル] KHR-3HV サーボセット', 34100, 34100, 0, 'approved'::public.subsidy_status),
  ('item_shared_radio', '[リハーサル] KRC-5FH 送受信機セット', 15950, 15950, 0, 'approved'::public.subsidy_status),
  ('item_unexecuted_tx', '[リハーサル] 未執行・返金申請あり', 10000, 10000, 3000, 'unexecuted'::public.subsidy_status),
  ('item_unexecuted_no_tx', '[リハーサル] 未執行・返金申請なし', 10000, 10000, 2000, 'unexecuted'::public.subsidy_status),
  ('item_paid', '[リハーサル] 受領済・旧方式のまま', 10000, 10000, 3000, 'paid'::public.subsidy_status)
) AS v(id_key, name, requested_amount, approved_amount, actual_amount, status);

INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  approval_status, receipt_url, created_by, approved_by, approved_at,
  financial_account_id, transaction_kind
)
SELECT
  (SELECT uuid_value FROM pg_temp.pr8_rehearsal_config WHERE key = v.id_key),
  v.date, v.amount, v.description,
  (SELECT uuid_value FROM pg_temp.pr8_rehearsal_config WHERE key = 'accounting_group'),
  (SELECT integer_value FROM pg_temp.pr8_rehearsal_config WHERE key = 'fiscal_year'),
  v.approval_status,
  v.receipt_url,
  (SELECT uuid_value FROM pg_temp.pr8_rehearsal_config WHERE key = 'accounting_profile'),
  CASE WHEN v.approval_status = 'approved'::public.approval_status
    THEN (SELECT uuid_value FROM pg_temp.pr8_rehearsal_config WHERE key = 'accounting_profile') END,
  CASE WHEN v.approval_status = 'approved'::public.approval_status
    THEN TIMESTAMPTZ '2026-10-09 12:00:00+09' END,
  (SELECT uuid_value FROM pg_temp.pr8_rehearsal_config WHERE key = 'cash_account'),
  'expense'
FROM (VALUES
  ('transaction_shared', DATE '2026-10-09', -186450, 'ロボット競技用部材 一式',
   'approved'::public.approval_status, 'rehearsal/khr-shared-receipt.jpg'),
  ('transaction_unexecuted', DATE '2026-11-20', -3000,
   '[リハーサル] 未執行・返金申請あり に使った部材',
   'pending'::public.approval_status, 'rehearsal/unexecuted-receipt.jpg')
) AS v(id_key, date, amount, description, approval_status, receipt_url);

COMMIT;
```

2件の領収書URLは `rehearsal/...` というダミー値で、Storageに実ファイルはありません。画面の領収書プレビューは開きませんが、移行判定と紐付けには影響しません。

共有のKHR-3HV経費申請は、保存済みの本番スナップショットでは「承認済・返金前」でした。その状態を再現するため、この共有分は `approved` にしています。未執行シナリオの経費申請は指定どおり `pending` です。

## 手順2：ステージングのフラグを有効にする

seedの成功後、同じステージング SQL Editor で実行します。最初のSELECTは `false`、UPDATEは1行を返すことを確認します。

```sql
BEGIN;
SELECT key, value FROM public.system_config
WHERE key = 'subsidy_linked_ledger_enabled' FOR UPDATE; -- false を確認
UPDATE public.system_config SET value = 'true'
WHERE key = 'subsidy_linked_ledger_enabled' AND value = 'false'; -- UPDATE 1 を確認
COMMIT;
```

## 手順3：管理者アカウントで画面からプレビューし、対象を順に移行

Vercel Preview の `/subsidies/manage` から「旧方式からの移行」を開きます。プレビューごとに金額と「集計への影響」を確認し、確認チェックを付けてから「移行する」を押します。移行は取り消せません。

1. **受付中・購入なし**：`[リハーサル] 受付中・購入なし` は `convertible:no_money` です。プレビューしてそのまま移行します。旧方式の行はなく、支出 `¥0` / 申請中 `¥0` / 収入 `¥0` / 残額 `¥0` の変化です。
2. **審査通過・購入前**：`[リハーサル] 審査通過・購入前` は `convertible:approved_no_purchase` です。算定額1万円の旧方式収入が外れ、支出 `¥0` / 申請中 `¥0` / 収入 `−¥10,000` / 残額 `−¥10,000` です。
3. **共有領収書の3品目**：3件とも `convertible:approved_no_purchase` です。続けて移行し、途中で共有経費申請を返金しないでください。各品目のプレビュー内で同じ会計グループの経費申請を検索し、検索語に `ロボット競技用部材` を入れます。候補欄には出ない設計なので、検索結果の「ロボット競技用部材 一式」（承認済、`−¥186,450`）を選び、次の配分を1件ずつ入力します。

   | 品目 | 入力する配分 | その品目の移行による変化 |
   |---|---:|---|
   | `[リハーサル] KHR-3HV 組立キット` | `136400` | 支出 `¥0` / 申請中 `¥0` / 収入 `−¥136,400` / 残額 `−¥136,400` |
   | `[リハーサル] KHR-3HV サーボセット` | `34100` | 支出 `¥0` / 申請中 `¥0` / 収入 `−¥34,100` / 残額 `−¥34,100` |
   | `[リハーサル] KRC-5FH 送受信機セット` | `15950` | 支出 `¥0` / 申請中 `¥0` / 収入 `−¥15,950` / 残額 `−¥15,950` |

   1件目の後の未配分額は `¥50,050`、2件目の後は `¥15,950`、3件目の後は `¥0` です。各回でプレビューを取り直し、表示された未配分額を確認します。合計配分は `¥186,450` です。
4. **未執行・返金申請あり**：`[リハーサル] 未執行・返金申請あり` は `convertible:unexecuted_with_candidate` です。候補の「[リハーサル] 未執行・返金申請あり に使った部材」（申請中、`−¥3,000`）を選び、`3000` を配分して移行します。変化は支出 `−¥3,000` / 申請中 `¥0` / 収入 `¥0` / 残額 `+¥3,000` です。
5. **未執行・返金申請なし**：`[リハーサル] 未執行・返金申請なし` は `needs_manual_action:reimbursement_not_filed` の事前対応対象として確認します。移行せず、旧方式のまま残します。
6. **受領済**：`[リハーサル] 受領済・旧方式のまま` は `not_convertible:paid_stays_legacy` です。プレビューに移行不可の理由が表示されることを確認し、移行しません。

## 手順4：読み取り専用チェックを依頼

画面操作後、メインエージェントに「ステージングのリハーサルが終わったので、PR8仕様 §12.5 のV1〜V9を読み取り専用で確認してください」と依頼します。V1〜V9のSQLは画面で操作する人の作業には含めません。

## 手順5：フラグを戻すか、そのままにする

続けて画面確認をする場合は `true` のままにできます。停止する場合はステージング SQL Editor で次を実行し、UPDATE 1を確認します。

```sql
UPDATE public.system_config SET value = 'false'
WHERE key = 'subsidy_linked_ledger_enabled' AND value = 'true';
```

フラグを戻しても変換記録と紐付けは追記専用・不変で、移行済みの品目は新方式のまま残ります。フラグを戻す操作ではseedデータも消えません。

seed行を画面から隠したい場合、管理者アカウントで `/subsidies/manage` の削除操作を使うと、リンクのない品目はソフト削除できます。共有領収書や未執行の経費申請を紐付けた品目は有効なリンクがある間ソフト削除できません。直接 `UPDATE deleted_at` は使わず、削除できないリンク付き品目はリハーサル記録として残してください。変換記録は品目をソフト削除しても消えません。
