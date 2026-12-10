# 支援金の新しい管理方式を有効にする

## 有効化前

- 8a のDBマイグレーションと8bのアプリが本番に反映済みであることを確認する。CIで支援金のテストを確認し、ステージングで有効化、2〜3件の移行、無効化を試す。
- 会計と管理者で、フラグ無効時に「旧方式からの移行」のプレビューが開けることを確認する。移行済み品目の管理者編集、会員の購入記録、経費申請の内訳、出納帳の表示はステージングで確認する。
- 会計が一覧の「事前対応が必要」の各品目について、対応して移行するか旧方式で扱うかを決める。現行年度の移行前集計を保存する。
- 有効な銀行の財布を確認する。複数ある場合は会計が入金登録時に選択する。操作の変更と予算残への影響を会員へ案内する。下記の無効化手順を確認する。

本番のSQL Editorで事前状態を確認する。初回の有効化直前はフラグが `false` で、件数はすべて0件を想定する。

```sql
SELECT key, value FROM public.system_config WHERE key = 'subsidy_linked_ledger_enabled';
SELECT
  (SELECT count(*) FROM public.subsidy_items WHERE ledger_mode = 'linked') AS linked_items,
  (SELECT count(*) FROM public.subsidy_item_links) AS links,
  (SELECT count(*) FROM public.subsidy_item_filings) AS filings,
  (SELECT count(*) FROM public.subsidy_item_conversions) AS conversions;
SELECT id, name FROM public.financial_accounts WHERE type = 'bank' AND is_active;
```

## 有効化と移行

準備が揃ったら、運用担当者が本番のSQL Editorで実行する。更新対象は1件。

```sql
UPDATE public.system_config SET value = 'true'
WHERE key = 'subsidy_linked_ledger_enabled' AND value = 'false'
RETURNING key, value;
```

1. 会員で支援金画面を開き、会計で支援金管理を開く。画面が正常に表示され、移行画面で有効と表示されることを確認する。
2. 受付中・受付済・申請中、審査通過、返金する未執行の順に、1件ずつプレビューを確認して移行する。審査通過で購入済みの場合は、会員が経費申請を提出した直後に紐付けて移行し、二重計上の時間を短くする。
3. 複数品目の領収書は、同じ経費申請を品目ごとに検索し、各品目の負担額のみを配分する。全品目の移行が済んでから返金する。
   移行の前に、編集画面で実経費額を入力しない。入力すると、移行するまでの間、旧方式の支出行と経費申請の両方が集計され、支出が二重になる（ステージングでの試行で確認）。実経費額が 0 のままでも、経費申請を紐付ければ移行できる。
4. 領収書提出済・受領済は旧方式で完了する。領収書受領済を移行する場合は審査通過に戻してからプレビューする。

## 無効化

追加の移行を止める場合は運用担当者が次を実行し、画面に無効と表示されることを確認する。完了済みの移行と紐付けは保持される。フラグを無効にすると、新規の「購入を記録」、既存経費申請の紐付け、支援課入金の登録は停止し、既存の紐付け済み品目の保守だけを継続できる。

```sql
UPDATE public.system_config SET value = 'false'
WHERE key = 'subsidy_linked_ledger_enabled' AND value = 'true'
RETURNING key, value;
```

## 検証SQL

フラグの監査ログ、移行記録、紐付けの整合を確認する。移行記録と監査ログの件数は一致し、整合性確認のクエリは0件を想定する。

```sql
-- V1 フラグと変更履歴
SELECT key, value FROM public.system_config WHERE key = 'subsidy_linked_ledger_enabled';
SELECT changed_at, actor_kind, old_data ->> 'value' AS old_value, new_data ->> 'value' AS new_value
FROM public.audit_logs
WHERE table_name = 'system_config' AND record_id = 'subsidy_linked_ledger_enabled'
ORDER BY changed_at DESC LIMIT 3;

-- V2 移行記録と品目の状態。物理削除済みの品目は NULL
SELECT c.converted_at, c.subsidy_item_id, si.name, si.status, si.ledger_mode,
       c.classification, c.report_delta,
       jsonb_array_length(c.attached_transactions) AS attached
FROM public.subsidy_item_conversions AS c
LEFT JOIN public.subsidy_items AS si ON si.id = c.subsidy_item_id
ORDER BY c.converted_at;

-- V3 旧方式の集計との差分（0件）
SELECT c.id
FROM public.subsidy_item_conversions AS c
CROSS JOIN LATERAL (
  SELECT c.item_before ->> 'status' AS status,
         COALESCE((c.item_before ->> 'actual_amount')::bigint, 0) AS actual,
         COALESCE((c.item_before ->> 'approved_amount')::bigint, 0) AS approved
) AS b
WHERE (c.report_delta ->> 'expenses')::bigint <>
        CASE WHEN b.status IN ('approved','receipt_received','receipt_submitted','paid','unexecuted')
              AND b.actual > 0 THEN -b.actual ELSE 0 END
   OR (c.report_delta ->> 'income')::bigint <>
        CASE WHEN b.status IN ('approved','receipt_received','receipt_submitted','paid')
              AND b.approved > 0 THEN -b.approved ELSE 0 END
   OR (c.report_delta ->> 'pending')::bigint <> 0;

-- V4 有効化前に作成された品目の移行記録（0件）
SELECT si.id, si.created_at
FROM public.subsidy_items AS si
WHERE si.ledger_mode = 'linked'
  AND NOT EXISTS (SELECT 1 FROM public.subsidy_item_conversions AS c WHERE c.subsidy_item_id = si.id)
  AND si.created_at < '<V1の有効化時刻>';

-- V5 紐付けと配分金額の整合性（各0件）
SELECT t.id FROM public.subsidy_item_links AS l
JOIN public.transactions AS t ON t.id = l.transaction_id
WHERE l.role = 'purchase'
GROUP BY t.id, t.amount
HAVING sum(l.allocated_amount)::bigint > pg_catalog.abs(t.amount::bigint);

SELECT l.id FROM public.subsidy_item_links AS l
JOIN public.subsidy_items AS si ON si.id = l.subsidy_item_id
JOIN public.transactions AS t ON t.id = l.transaction_id
WHERE si.ledger_mode <> 'linked'
   OR si.accounting_group_id IS DISTINCT FROM t.accounting_group_id
   OR t.subsidy_item_id IS NOT NULL;

-- V6 旧方式の紐付けが残っている新方式の品目（0件）
SELECT t.id FROM public.transactions AS t
JOIN public.subsidy_items AS si ON si.id = t.subsidy_item_id
WHERE si.ledger_mode = 'linked';

-- V7 過年度の集計（初回の有効化時は legacy_virtual のみ）
SELECT si.fiscal_year_id, si.ledger_mode, count(*)
FROM public.subsidy_items AS si
JOIN public.fiscal_years AS fy ON fy.year = si.fiscal_year_id
WHERE fy.is_current IS NOT TRUE
GROUP BY 1, 2 ORDER BY 1, 2;

-- V8 現行年度のグループ別旧方式集計。移行の前後で集計し、差を移行記録と照合する
SELECT ag.name AS group_name,
  sum(CASE WHEN COALESCE(si.actual_amount, 0) > 0 THEN si.actual_amount ELSE 0 END) AS virtual_expenses,
  sum(CASE WHEN si.status <> 'unexecuted' AND COALESCE(si.approved_amount, 0) > 0
           THEN si.approved_amount ELSE 0 END) AS virtual_income,
  count(*) AS legacy_items
FROM public.subsidy_items AS si
JOIN public.fiscal_years AS fy ON fy.year = si.fiscal_year_id AND fy.is_current IS TRUE
LEFT JOIN public.accounting_groups AS ag ON ag.id = si.accounting_group_id
WHERE si.deleted_at IS NULL AND si.ledger_mode = 'legacy_virtual'
  AND si.status IN ('approved','receipt_received','receipt_submitted','paid','unexecuted')
GROUP BY ag.name ORDER BY ag.name;

-- V9 移行記録と監査ログ（同数）
SELECT (SELECT count(*) FROM public.subsidy_item_conversions) AS conversions,
       (SELECT count(*) FROM public.audit_logs
         WHERE source = 'db_rpc' AND table_name = 'subsidy_items'
           AND new_data -> '_rpc' ->> 'name' = 'convert_subsidy_to_linked') AS audit_rows;
```
