-- pgTAP: Issue #90 PR8 stage 8a. get_subsidy_conversion_inventory against the
-- literal §4.3 inventory SQL. Spec: .claude/docs/plans/subsidy-pr8-spec.md
-- section 11.1 item 17 (and the item-7 paid + FK case).
--
-- Every §4.2 reason is covered except unknown_status, which no current
-- subsidy_status value reaches (the ELSE branch guards future enum values).
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT no_plan();

CREATE FUNCTION pg_temp.act(p_user uuid, p_extra jsonb DEFAULT '{}'::jsonb)
RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims',
    (jsonb_build_object('sub', p_user, 'role', 'authenticated') || p_extra)::text, true);
$$;
GRANT EXECUTE ON FUNCTION pg_temp.act(uuid, jsonb) TO authenticated;

-- ---------------------------------------------------------------------------
-- Fixtures: users 01 applicant, 02 会計, 03 admin, 04 Tier 7 + 会計,
-- 06 password pending + 会計.
-- ---------------------------------------------------------------------------
INSERT INTO auth.users (id, email)
SELECT ('e8000000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid,
       'pr8-inv-' || n || '@example.test'
FROM generate_series(1, 6) AS n;
INSERT INTO public.profiles (id, name, student_number, grade)
SELECT u.id, 'PR8 inv ' || right(u.id::text, 2), '99810' || right(u.id::text, 2), 2
FROM auth.users AS u WHERE u.id::text LIKE 'e8000000-0000-4000-8000-%'
ON CONFLICT (id) DO NOTHING;
INSERT INTO public.user_roles (user_id, role_id)
SELECT u.user_id::uuid, r.id
FROM (VALUES
  ('e8000000-0000-4000-8000-000000000002', '会計'),
  ('e8000000-0000-4000-8000-000000000004', '会計'),
  ('e8000000-0000-4000-8000-000000000004', '仮部員'),
  ('e8000000-0000-4000-8000-000000000006', '会計')
) AS u(user_id, role_name)
JOIN LATERAL (SELECT ro.id FROM public.roles AS ro WHERE ro.name = u.role_name ORDER BY ro.id LIMIT 1) AS r ON true;
INSERT INTO public.user_roles (user_id, role_id)
SELECT 'e8000000-0000-4000-8000-000000000003', r.id
FROM public.roles AS r WHERE r.type = 'admin' ORDER BY r.id LIMIT 1;

INSERT INTO public.accounting_groups (id, name, type) VALUES
  ('e8300000-0000-4000-8000-000000000001', 'PR8 inv group A', 'general'),
  ('e8300000-0000-4000-8000-000000000002', 'PR8 inv group B', 'general');
INSERT INTO public.financial_accounts (id, name, type, is_active, display_order) VALUES
  ('e8700000-0000-4000-8000-000000000001', 'PR8 inv cash', 'cash', true, -9810);

UPDATE public.fiscal_years SET is_current = false WHERE is_current;
INSERT INTO public.fiscal_years (year, start_date, end_date, is_current) VALUES
  (2096, DATE '2096-04-01', DATE '2097-03-31', false),
  (2097, DATE '2097-04-01', DATE '2098-03-31', true);

-- Items (FY 2097 unless noted). Names are distinct so name matches are
-- deliberate; actual amounts are distinct so amount matches are too.
INSERT INTO public.subsidy_items (
  id, category, term, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, approved_amount, actual_amount, receipt_url, justification,
  status, ledger_mode, filing_locked, deleted_at
)
SELECT ('e8500000-0000-4000-8000-0000000000' || lpad(v.n::text, 2, '0'))::uuid,
  'activity', 1, 'equipment', v.grp::uuid, 'e8000000-0000-4000-8000-000000000001', v.fy,
  v.name, 20000, v.approved, v.actual, v.receipt, 'pr8 inventory',
  v.status::public.subsidy_status, v.mode, v.locked, CASE WHEN v.deleted THEN now() END
FROM (VALUES
  (1, '在庫A削除済', 'approved', 9000, 1101, NULL, 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', false, true),
  (2, '在庫A新方式', 'approved', 9000, 0, NULL, 'e8300000-0000-4000-8000-000000000001', 2097, 'linked', false, false),
  (3, '在庫A凍結', 'approved', 9000, 0, NULL, 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', true, false),
  (4, '在庫A提出単独', 'receipt_submitted', 9000, 1104, NULL, 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', false, false),
  (5, '在庫A受領済', 'paid', 9000, 1105, NULL, 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', false, false),
  (6, '在庫A受領済FK', 'paid', 9000, 1106, NULL, 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', false, false),
  (7, '在庫A受領済重複', 'paid', 9000, 1107, NULL, 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', false, false),
  (8, '在庫A提出済重複', 'receipt_submitted', 9000, 1108, NULL, 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', false, false),
  (9, '在庫A却下', 'rejected', NULL, 0, NULL, 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', false, false),
  (10, '在庫A不採択', 'application_rejected', NULL, 0, NULL, 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', false, false),
  (11, '在庫A審査通過FK', 'approved', 9000, 1111, NULL, 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', false, false),
  (12, '在庫A受付中', 'pending', NULL, 0, NULL, 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', false, false),
  (13, '在庫A申請中', 'application_in_progress', NULL, 0, NULL, 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', false, false),
  (14, '在庫A承認額なし', 'approved', NULL, 1114, NULL, 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', false, false),
  (15, '在庫A領収書のみ', 'approved', 9000, 0, 'e8000000-0000-4000-8000-000000000001/inv15.jpg', 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', false, false),
  (16, '在庫A未購入', 'approved', 9000, 0, NULL, 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', false, false),
  (17, '在庫A領収書と候補', 'approved', 9000, 0, 'e8000000-0000-4000-8000-000000000001/inv17.jpg', 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', false, false),
  (18, '在庫A候補あり', 'approved', 9000, 1118, NULL, 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', false, false),
  (19, '在庫A未申請', 'approved', 9000, 1119, NULL, 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', false, false),
  (20, '在庫A受領', 'receipt_received', 9000, 1120, NULL, 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', false, false),
  (21, '在庫A未執行候補', 'unexecuted', 9000, 1121, NULL, 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', false, false),
  (22, '在庫A未執行立替', 'unexecuted', 9000, 1122, NULL, 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', false, false),
  (23, '在庫A未執行のみ', 'unexecuted', 9000, 0, NULL, 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', false, false),
  (24, '在庫A会計受付', 'accounting_received', NULL, 0, NULL, 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', false, false),
  (25, '在庫B候補あり', 'approved', 9000, 1125, NULL, 'e8300000-0000-4000-8000-000000000002', 2097, 'legacy_virtual', false, false),
  (26, '在庫A削除済受付中', 'pending', NULL, 0, NULL, 'e8300000-0000-4000-8000-000000000001', 2097, 'legacy_virtual', false, true),
  (27, '在庫A過年度', 'approved', 9000, 1127, NULL, 'e8300000-0000-4000-8000-000000000001', 2096, 'legacy_virtual', false, false)
) AS v(n, name, status, approved, actual, receipt, grp, fy, mode, locked, deleted);

INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id, financial_account_id,
  transaction_kind, approval_status, created_by, approved_by, approved_at, receipt_url,
  subsidy_item_id, deleted_at
)
SELECT ('e8600000-0000-4000-8000-0000000000' || lpad(v.n::text, 2, '0'))::uuid,
  v.d, v.amount, v.descr, v.grp::uuid, 2097, 'e8700000-0000-4000-8000-000000000001',
  'expense', v.approval::public.approval_status, 'e8000000-0000-4000-8000-000000000001',
  CASE WHEN v.approval IN ('approved', 'refunded', 'accepted') THEN 'e8000000-0000-4000-8000-000000000002'::uuid END,
  CASE WHEN v.approval IN ('approved', 'refunded', 'accepted') THEN now() END,
  CASE WHEN v.receipt THEN 'e8000000-0000-4000-8000-000000000001/it' || v.n || '.jpg' END,
  v.fk::uuid, NULL
FROM (VALUES
  -- Legacy FK rows: paid item 6 (stays legacy) and approved item 11 (needs action).
  (1, DATE '2097-05-01', -1106, 'FK 受領済', 'e8300000-0000-4000-8000-000000000001', 'approved', true, 'e8500000-0000-4000-8000-000000000006'),
  (2, DATE '2097-05-01', -1111, 'FK 審査通過', 'e8300000-0000-4000-8000-000000000001', 'pending', true, 'e8500000-0000-4000-8000-000000000011'),
  -- Candidates.
  (3, DATE '2097-05-02', -1107, '別件', 'e8300000-0000-4000-8000-000000000001', 'approved', true, NULL),
  (4, DATE '2097-05-03', -500, '在庫A提出済重複 の部品', 'e8300000-0000-4000-8000-000000000001', 'pending', true, NULL),
  (5, DATE '2097-05-04', -700, '在庫A領収書と候補 購入', 'e8300000-0000-4000-8000-000000000001', 'pending', true, NULL),
  (6, DATE '2097-05-05', -1118, '金額一致', 'e8300000-0000-4000-8000-000000000001', 'refunded', true, NULL),
  (7, DATE '2097-05-06', -300, '在庫A候補あり 名前一致', 'e8300000-0000-4000-8000-000000000001', 'accepted', true, NULL),
  (8, DATE '2097-05-07', -900, '在庫A未執行候補 立替', 'e8300000-0000-4000-8000-000000000001', 'pending', true, NULL),
  (9, DATE '2097-05-08', -1125, 'B 群の購入', 'e8300000-0000-4000-8000-000000000002', 'pending', true, NULL),
  -- Non-candidates: no receipt, rejected, other group, name in another group.
  (10, DATE '2097-05-09', -1119, '在庫A未申請', 'e8300000-0000-4000-8000-000000000001', 'pending', false, NULL),
  (11, DATE '2097-05-10', -1122, '在庫A未執行立替', 'e8300000-0000-4000-8000-000000000001', 'rejected', true, NULL),
  (12, DATE '2097-05-11', -1121, '在庫A受領 (B 群)', 'e8300000-0000-4000-8000-000000000002', 'pending', true, NULL)
) AS v(n, d, amount, descr, grp, approval, receipt, fk);

-- Item 2 is linked with T3 partly allocated (unallocated 107 remains);
-- item 3 is frozen and also has a filing.
INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by) VALUES
  ('e8500000-0000-4000-8000-000000000002', 'e8600000-0000-4000-8000-000000000003', 'purchase', 1000, 'e8000000-0000-4000-8000-000000000002');
INSERT INTO public.subsidy_item_filings (subsidy_item_id, filing_no, item_version, from_status,
  filed_by, snapshot, snapshot_sha256, operation_id)
VALUES ('e8500000-0000-4000-8000-000000000003', 1, 1, 'receipt_received',
  'e8000000-0000-4000-8000-000000000002', '{"schema_version":1}'::jsonb, repeat('b', 64), gen_random_uuid());

-- ---------------------------------------------------------------------------
-- The literal §4.3 inventory SQL, output (1), copied verbatim.
-- ---------------------------------------------------------------------------
CREATE TEMP VIEW pr8_spec_inventory AS
-- PR8 inventory (read-only). Current fiscal year only, soft-deleted rows included.
WITH current_fy AS (
  SELECT fy.year
  FROM public.fiscal_years AS fy
  WHERE fy.is_current IS TRUE
),
item_facts AS (
  SELECT
    si.id,
    si.name,
    si.status::text AS status,
    si.ledger_mode,
    si.deleted_at,
    si.filing_locked,
    si.accounting_group_id,
    ag.name AS group_name,
    si.fiscal_year_id,
    si.requested_amount,
    si.approved_amount,
    COALESCE(si.actual_amount, 0) AS actual_amount,
    NULLIF(pg_catalog.btrim(COALESCE(si.receipt_url, '')), '') IS NOT NULL AS has_item_receipt,
    (SELECT count(*) FROM public.transactions AS t
      WHERE t.subsidy_item_id = si.id) AS legacy_fk_tx_count,
    (SELECT count(*) FROM public.subsidy_item_links AS l
      WHERE l.subsidy_item_id = si.id) AS link_count,
    (SELECT count(*) FROM public.subsidy_item_filings AS f
      WHERE f.subsidy_item_id = si.id) AS filing_count,
    (
      SELECT count(*)
      FROM public.transactions AS t
      WHERE t.accounting_group_id = si.accounting_group_id
        AND t.deleted_at IS NULL
        AND t.transaction_kind = 'expense'
        AND t.amount < 0
        AND t.transfer_id IS NULL
        AND t.subsidy_item_id IS NULL
        AND NULLIF(pg_catalog.btrim(COALESCE(t.receipt_url, '')), '') IS NOT NULL
        AND (
          t.approval_status IN ('pending', 'approved', 'refunded')
          OR (t.approval_status IN ('accepted', 'receipt_received')
              AND t.approved_by IS NOT NULL AND t.approved_at IS NOT NULL)
        )
        AND NOT EXISTS (
          SELECT 1 FROM public.subsidy_item_links AS gl
          WHERE gl.transaction_id = t.id AND gl.role = 'grant'
        )
        AND NOT (
          t.approval_status = 'refunded'
          AND EXISTS (SELECT 1 FROM public.subsidy_item_links AS pl
                      WHERE pl.transaction_id = t.id)
        )
        AND pg_catalog.abs(t.amount::bigint) > COALESCE((
          SELECT sum(pl.allocated_amount)::bigint
          FROM public.subsidy_item_links AS pl
          WHERE pl.transaction_id = t.id AND pl.role = 'purchase'
        ), 0)
        AND (
          (COALESCE(si.actual_amount, 0) > 0
            AND pg_catalog.abs(t.amount::bigint) = si.actual_amount)
          OR (pg_catalog.char_length(pg_catalog.btrim(si.name)) > 0
            AND pg_catalog.strpos(t.description, pg_catalog.btrim(si.name)) > 0)
        )
    ) AS candidate_count
  FROM public.subsidy_items AS si
  LEFT JOIN public.accounting_groups AS ag ON ag.id = si.accounting_group_id
  WHERE si.fiscal_year_id IN (SELECT year FROM current_fy)
),
classified AS (
  SELECT f.*,
    CASE
      WHEN f.deleted_at IS NOT NULL THEN 'not_convertible:soft_deleted'
      WHEN f.ledger_mode = 'linked' THEN 'not_convertible:already_linked'
      WHEN f.filing_locked OR f.link_count > 0 OR f.filing_count > 0
        THEN 'needs_manual_action:inconsistent_legacy_state'
      WHEN f.status = 'receipt_submitted' THEN 'not_convertible:submitted_stays_legacy'
      WHEN f.status = 'paid' THEN 'not_convertible:paid_stays_legacy'
      WHEN f.status IN ('rejected', 'application_rejected')
        THEN 'not_convertible:terminal_no_money'
      WHEN f.legacy_fk_tx_count > 0 THEN 'needs_manual_action:legacy_fk_transactions'
      WHEN f.status IN ('pending', 'accounting_received', 'application_in_progress')
        THEN 'convertible:no_money'
      WHEN f.status = 'approved' AND COALESCE(f.approved_amount, 0) <= 0
        THEN 'needs_manual_action:approved_amount_missing'
      WHEN f.status = 'approved' AND f.actual_amount = 0
        AND f.has_item_receipt AND f.candidate_count = 0
        THEN 'needs_manual_action:receipt_without_actual'
      WHEN f.status = 'approved' AND f.actual_amount = 0
        THEN 'convertible:approved_no_purchase'
      WHEN f.status = 'approved' AND f.candidate_count > 0
        THEN 'convertible:approved_with_candidate'
      WHEN f.status = 'approved' THEN 'needs_manual_action:purchase_not_filed'
      WHEN f.status = 'receipt_received' THEN 'needs_manual_action:move_back_to_approved'
      WHEN f.status = 'unexecuted' AND f.candidate_count > 0
        THEN 'convertible:unexecuted_with_candidate'
      WHEN f.status = 'unexecuted' AND f.actual_amount > 0
        THEN 'needs_manual_action:reimbursement_not_filed'
      WHEN f.status = 'unexecuted' THEN 'not_convertible:unexecuted_no_purchase'
      ELSE 'needs_manual_action:unknown_status'
    END AS classification,
    -- Informational (§4.2): a finished legacy item that may be double-counted
    -- with an unlinked 経費申請. Not a conversion path.
    (f.ledger_mode = 'legacy_virtual' AND f.deleted_at IS NULL
      AND f.status IN ('receipt_submitted', 'paid')
      AND f.candidate_count > 0) AS possible_double_count,
    -- Deltas are reported only for statuses PR8 can convert (convertible or
    -- needs_manual_action). 領収書提出済 / 受領済 stay legacy and keep counting
    -- in legacy mode, so their delta is 0 here (review N8); their legacy
    -- contribution is still given by the §4.1 formula.
    CASE
      WHEN f.ledger_mode = 'legacy_virtual' AND f.deleted_at IS NULL
        AND f.status IN ('approved', 'receipt_received', 'unexecuted')
        AND f.actual_amount > 0
      THEN -f.actual_amount::bigint ELSE 0
    END AS expenses_delta,
    CASE
      WHEN f.ledger_mode = 'legacy_virtual' AND f.deleted_at IS NULL
        AND f.status IN ('approved', 'receipt_received')
        AND COALESCE(f.approved_amount, 0) > 0
      THEN -f.approved_amount::bigint ELSE 0
    END AS income_delta
  FROM item_facts AS f
)
-- (1) Detail
SELECT
  pg_catalog.split_part(c.classification, ':', 1) AS class,
  pg_catalog.split_part(c.classification, ':', 2) AS reason,
  c.group_name, c.name, c.id, c.status,
  c.requested_amount, c.approved_amount, c.actual_amount,
  c.has_item_receipt, c.candidate_count, c.legacy_fk_tx_count,
  c.possible_double_count,
  c.expenses_delta, c.income_delta,
  c.income_delta - c.expenses_delta AS remaining_delta
FROM classified AS c
ORDER BY class, reason, c.group_name, c.name;

-- Expected reasons, independent of both implementations.
CREATE TEMP TABLE pr8_expected(n integer, reason text, pdc boolean);
INSERT INTO pr8_expected VALUES
  (1, 'soft_deleted', false), (2, 'already_linked', false), (3, 'inconsistent_legacy_state', false),
  (4, 'submitted_stays_legacy', false), (5, 'paid_stays_legacy', false), (6, 'paid_stays_legacy', false),
  (7, 'paid_stays_legacy', true), (8, 'submitted_stays_legacy', true), (9, 'terminal_no_money', false),
  (10, 'terminal_no_money', false), (11, 'legacy_fk_transactions', false), (12, 'no_money', false),
  (13, 'no_money', false), (14, 'approved_amount_missing', false), (15, 'receipt_without_actual', false),
  (16, 'approved_no_purchase', false), (17, 'approved_no_purchase', false), (18, 'approved_with_candidate', false),
  (19, 'purchase_not_filed', false), (20, 'move_back_to_approved', false), (21, 'unexecuted_with_candidate', false),
  (22, 'reimbursement_not_filed', false), (23, 'unexecuted_no_purchase', false), (24, 'no_money', false),
  (25, 'approved_with_candidate', false), (26, 'soft_deleted', false);

CREATE TEMP TABLE pr8_inv(label text PRIMARY KEY, body jsonb);
GRANT ALL ON pr8_inv TO authenticated;

-- ---------------------------------------------------------------------------
-- Authorization
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('e8000000-0000-4000-8000-000000000001');
SELECT throws_ok($$SELECT public.get_subsidy_conversion_inventory()$$,
  '42501', 'subsidy_conversion_permission_denied', 'an applicant cannot read the inventory');
SELECT pg_temp.act('e8000000-0000-4000-8000-000000000004');
SELECT throws_ok($$SELECT public.get_subsidy_conversion_inventory()$$,
  '42501', 'subsidy_conversion_permission_denied', 'Tier 7 with 会計 cannot read the inventory');
SELECT pg_temp.act('e8000000-0000-4000-8000-000000000006', '{"app_metadata":{"must_change_password":true}}');
SELECT throws_ok($$SELECT public.get_subsidy_conversion_inventory()$$,
  '42501', 'subsidy_conversion_permission_denied', 'a password-change-pending 会計 cannot read the inventory');
SELECT set_config('request.jwt.claims', '{"role":"authenticated"}', true);
SELECT throws_ok($$SELECT public.get_subsidy_conversion_inventory()$$,
  '42501', 'subsidy_conversion_permission_denied', 'a claim without a subject cannot read the inventory');

SELECT pg_temp.act('e8000000-0000-4000-8000-000000000003');
INSERT INTO pr8_inv SELECT 'admin', public.get_subsidy_conversion_inventory();
SELECT pg_temp.act('e8000000-0000-4000-8000-000000000002');
INSERT INTO pr8_inv SELECT 'accounting', public.get_subsidy_conversion_inventory();
RESET ROLE;

CREATE TEMP VIEW pr8_admin_items AS
  SELECT e.value AS item, (e.value ->> 'id')::uuid AS id
  FROM pr8_inv AS i, jsonb_array_elements(i.body -> 'items') AS e(value) WHERE i.label = 'admin';
CREATE TEMP VIEW pr8_accounting_items AS
  SELECT e.value AS item, (e.value ->> 'id')::uuid AS id
  FROM pr8_inv AS i, jsonb_array_elements(i.body -> 'items') AS e(value) WHERE i.label = 'accounting';

SELECT is((SELECT (body ->> 'schema_version') || ',' || (body ->> 'fiscal_year_id') || ',' || (body ->> 'flag_enabled')
  FROM pr8_inv WHERE label = 'admin'), '1,2097,false', 'header: schema version, current FY, flag');

-- (a) Admin: the same class/reason per item as the literal §4.3 query.
SELECT is((SELECT count(*) FROM pr8_admin_items), (SELECT count(*) FROM pr8_spec_inventory),
  '(a) admin: one entry per current-FY item, soft-deleted included');
SELECT is((SELECT count(*) FROM pr8_spec_inventory), 26::bigint, '(a) the §4.3 query sees the 26 current-FY fixtures');
SELECT is((SELECT count(*) FROM pr8_spec_inventory AS s FULL JOIN pr8_admin_items AS a ON a.id = s.id
  WHERE row(s.class, s.reason) IS DISTINCT FROM row(a.item ->> 'class', a.item ->> 'reason')), 0::bigint,
  '(a) admin: class and reason equal the §4.3 query for every item');
SELECT is((SELECT count(*) FROM pr8_spec_inventory AS s JOIN pr8_admin_items AS a ON a.id = s.id
  WHERE s.reason <> 'soft_deleted'
    AND row(s.possible_double_count, -s.expenses_delta, s.income_delta, s.remaining_delta)
      IS DISTINCT FROM row((a.item ->> 'possible_double_count')::boolean,
        -(a.item -> 'report_delta' ->> 'expenses')::bigint, (a.item -> 'report_delta' ->> 'income')::bigint,
        (a.item -> 'report_delta' ->> 'remaining')::bigint)), 0::bigint,
  '(a) admin: deltas and possible_double_count equal the §4.3 query');
SELECT is((SELECT count(*) FROM pr8_spec_inventory AS s JOIN pr8_admin_items AS a ON a.id = s.id
  WHERE s.reason <> 'soft_deleted'
    AND row(s.name, s.status, s.approved_amount, s.actual_amount, s.has_item_receipt)
      IS DISTINCT FROM row(a.item ->> 'name', a.item ->> 'status', (a.item ->> 'approved_amount')::integer,
        (a.item ->> 'actual_amount')::integer, (a.item ->> 'has_item_receipt')::boolean)), 0::bigint,
  '(a) admin: item facts equal the §4.3 query');
SELECT is((SELECT count(*) FROM pr8_spec_inventory AS s JOIN pr8_admin_items AS a ON a.id = s.id
  WHERE s.reason NOT IN ('soft_deleted', 'already_linked')
    AND s.candidate_count <> jsonb_array_length(a.item -> 'candidates')), 0::bigint,
  '(a) admin: candidate lists have the §4.3 candidate count for every live legacy item');
SELECT is((SELECT count(*) FROM pr8_expected AS e
  JOIN pr8_admin_items AS a ON a.id = ('e8500000-0000-4000-8000-0000000000' || lpad(e.n::text, 2, '0'))::uuid
  WHERE a.item ->> 'reason' = e.reason), 26::bigint, 'every fixture has its expected reason');
SELECT is((SELECT string_agg(DISTINCT e.reason, ',' ORDER BY e.reason) FROM pr8_expected AS e),
  'already_linked,approved_amount_missing,approved_no_purchase,approved_with_candidate,inconsistent_legacy_state,legacy_fk_transactions,move_back_to_approved,no_money,paid_stays_legacy,purchase_not_filed,receipt_without_actual,reimbursement_not_filed,soft_deleted,submitted_stays_legacy,terminal_no_money,unexecuted_no_purchase,unexecuted_with_candidate',
  'the fixtures cover every reachable §4.2 reason');
SELECT is((SELECT a.item - 'id' FROM pr8_admin_items AS a WHERE a.id = 'e8500000-0000-4000-8000-000000000001'),
  '{"deleted":true,"class":"not_convertible","reason":"soft_deleted"}'::jsonb,
  '(a) a soft-deleted item carries only id, deleted, class and reason');
SELECT is((SELECT a.item ->> 'reason' FROM pr8_admin_items AS a WHERE a.id = 'e8500000-0000-4000-8000-000000000006'),
  'paid_stays_legacy', '(item 7) a paid item with one legacy FK transaction is paid_stays_legacy');
SELECT is((SELECT a.item ->> 'reason' FROM pr8_admin_items AS a WHERE a.id = 'e8500000-0000-4000-8000-000000000011'),
  'legacy_fk_transactions', 'an approved item with a legacy FK transaction still needs action');
SELECT is((SELECT jsonb_agg(s ORDER BY s ->> 'class', s ->> 'reason') FROM pr8_inv AS i,
    jsonb_array_elements(i.body -> 'summary') AS s WHERE i.label = 'admin'),
  (SELECT jsonb_agg(jsonb_build_object('class', x.class, 'reason', x.reason, 'items', x.items) ORDER BY x.class, x.reason)
   FROM (SELECT class, reason, count(*) AS items FROM pr8_spec_inventory GROUP BY class, reason) AS x),
  '(a) the summary equals the §4.3 counts per class and reason');
SELECT ok(NOT EXISTS (SELECT 1 FROM pr8_admin_items WHERE id = 'e8500000-0000-4000-8000-000000000027'),
  'a past-FY item is not in the inventory');

-- Candidates: order, fields and the §4.1 predicate.
SELECT is((SELECT jsonb_agg(c ->> 'transaction_id' ORDER BY o) FROM pr8_admin_items AS a,
    jsonb_array_elements(a.item -> 'candidates') WITH ORDINALITY AS x(c, o)
  WHERE a.id = 'e8500000-0000-4000-8000-000000000018'),
  '["e8600000-0000-4000-8000-000000000006","e8600000-0000-4000-8000-000000000007"]'::jsonb,
  'candidates: the exact amount match ranks before the name match (refunded and accepted+approved included)');
SELECT is((SELECT c - 'version' - 'created_by' FROM pr8_admin_items AS a, jsonb_array_elements(a.item -> 'candidates') AS c
  WHERE a.id = 'e8500000-0000-4000-8000-000000000018' AND c ->> 'transaction_id' = 'e8600000-0000-4000-8000-000000000006'),
  '{"transaction_id":"e8600000-0000-4000-8000-000000000006","date":"2097-05-05","amount":1118,"approval_status":"refunded","description":"金額一致","receipt_present":true,"unallocated_amount":1118,"exact_amount_match":true,"name_match":false}'::jsonb,
  'candidates: the specified fields');
SELECT is((SELECT jsonb_agg(c ->> 'transaction_id') FROM pr8_admin_items AS a, jsonb_array_elements(a.item -> 'candidates') AS c
  WHERE a.id = 'e8500000-0000-4000-8000-000000000007'),
  '["e8600000-0000-4000-8000-000000000003"]'::jsonb, 'a partly allocated 経費申請 is still a candidate');
SELECT is((SELECT c ->> 'unallocated_amount' FROM pr8_admin_items AS a, jsonb_array_elements(a.item -> 'candidates') AS c
  WHERE a.id = 'e8500000-0000-4000-8000-000000000007'), '107', 'unallocated_amount subtracts existing purchase links');
SELECT is((SELECT jsonb_array_length(a.item -> 'candidates') FROM pr8_admin_items AS a
  WHERE a.id = 'e8500000-0000-4000-8000-000000000019'), 0, 'a 経費申請 without a receipt is not a candidate');
SELECT is((SELECT jsonb_array_length(a.item -> 'candidates') FROM pr8_admin_items AS a
  WHERE a.id = 'e8500000-0000-4000-8000-000000000022'), 0, 'a rejected 経費申請 is not a candidate');
SELECT is((SELECT jsonb_array_length(a.item -> 'candidates') FROM pr8_admin_items AS a
  WHERE a.id = 'e8500000-0000-4000-8000-000000000020'), 0, 'a 経費申請 of another group is not a candidate');
SELECT is((SELECT jsonb_array_length(a.item -> 'candidates') FROM pr8_admin_items AS a
  WHERE a.id = 'e8500000-0000-4000-8000-000000000011'), 0, 'a legacy FK row is not a candidate');

-- (b) 会計: the §4.3 result minus the soft-deleted rows.
SELECT is((SELECT count(*) FROM pr8_accounting_items), (SELECT count(*) FROM pr8_spec_inventory WHERE reason <> 'soft_deleted'),
  '(b) 会計: one entry per live current-FY item');
SELECT is((SELECT count(*) FROM (SELECT * FROM pr8_spec_inventory WHERE reason <> 'soft_deleted') AS s
  FULL JOIN pr8_accounting_items AS a ON a.id = s.id
  WHERE row(s.class, s.reason, s.possible_double_count) IS DISTINCT FROM
    row(a.item ->> 'class', a.item ->> 'reason', (a.item ->> 'possible_double_count')::boolean)), 0::bigint,
  '(b) 会計: class, reason and possible_double_count equal the §4.3 query without soft-deleted rows');
SELECT is((SELECT count(*) FROM pr8_inv AS i, jsonb_array_elements(i.body -> 'summary') AS s
  WHERE i.label = 'accounting' AND s ->> 'reason' = 'soft_deleted'), 0::bigint, '(b) 会計: no soft_deleted summary entry');
SELECT is((SELECT count(*) FROM pr8_accounting_items WHERE (item ->> 'deleted')::boolean), 0::bigint,
  '(b) 会計: no deleted item entry');
SELECT is((SELECT count(*) FROM pr8_accounting_items AS c JOIN pr8_admin_items AS a ON a.id = c.id
  WHERE c.item IS DISTINCT FROM a.item), 0::bigint, '(b) 会計 and admin see identical live entries');

-- (d) possible_double_count.
SELECT is((SELECT string_agg(right(a.id::text, 2), ',' ORDER BY a.id) FROM pr8_admin_items AS a
  WHERE (a.item ->> 'possible_double_count')::boolean), '07,08',
  '(d) possible_double_count is true exactly for the live 受領済 / 提出済 items with a candidate');
SELECT is((SELECT count(*) FROM pr8_expected AS e
  JOIN pr8_admin_items AS a ON a.id = ('e8500000-0000-4000-8000-0000000000' || lpad(e.n::text, 2, '0'))::uuid
  WHERE e.reason <> 'soft_deleted' AND (a.item ->> 'possible_double_count')::boolean IS DISTINCT FROM e.pdc), 0::bigint,
  '(d) possible_double_count matches the expected value for every live item');
SELECT is((SELECT jsonb_agg(jsonb_build_array(a.item ->> 'class', a.item ->> 'reason', a.item -> 'report_delta') ORDER BY a.id)
  FROM pr8_admin_items AS a WHERE a.id IN ('e8500000-0000-4000-8000-000000000007', 'e8500000-0000-4000-8000-000000000008')),
  '[["not_convertible","paid_stays_legacy",{"expenses":0,"pending":0,"income":0,"remaining":0}],["not_convertible","submitted_stays_legacy",{"expenses":0,"pending":0,"income":0,"remaining":0}]]'::jsonb,
  '(d) the flag leaves class, reason and a zero report_delta unchanged');

-- Deltas for the convertible statuses.
SELECT is((SELECT a.item -> 'report_delta' FROM pr8_admin_items AS a WHERE a.id = 'e8500000-0000-4000-8000-000000000018'),
  '{"expenses":-1118,"pending":0,"income":-9000,"remaining":-7882}'::jsonb, '審査通過: both virtual rows are removed');
SELECT is((SELECT a.item -> 'report_delta' FROM pr8_admin_items AS a WHERE a.id = 'e8500000-0000-4000-8000-000000000022'),
  '{"expenses":-1122,"pending":0,"income":0,"remaining":1122}'::jsonb, '未執行: only the virtual expense is removed');

-- (c) RLS: a candidate the caller cannot read is not returned. Any 会計 may
-- read every group, so a test-only restrictive policy stands in for a group
-- the caller cannot read (RLS-equivalent: the RPC is SECURITY INVOKER).
CREATE POLICY pr8_test_hide_group_b ON public.transactions AS RESTRICTIVE FOR SELECT TO authenticated
  USING (accounting_group_id <> 'e8300000-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('e8000000-0000-4000-8000-000000000002');
INSERT INTO pr8_inv SELECT 'accounting_hidden', public.get_subsidy_conversion_inventory();
RESET ROLE;
SELECT is((SELECT jsonb_build_array(e.value ->> 'reason', jsonb_array_length(e.value -> 'candidates'))
  FROM pr8_inv AS i, jsonb_array_elements(i.body -> 'items') AS e(value)
  WHERE i.label = 'accounting_hidden' AND e.value ->> 'id' = 'e8500000-0000-4000-8000-000000000025'),
  '["purchase_not_filed", 0]'::jsonb, '(c) a hidden group''s candidate is not received (and not counted)');
SELECT is((SELECT jsonb_array_length(a.item -> 'candidates') FROM pr8_admin_items AS a
  WHERE a.id = 'e8500000-0000-4000-8000-000000000025'), 1, '(c) the unrestricted read sees that candidate');
SELECT is((SELECT count(*) FROM pr8_inv AS i, jsonb_array_elements(i.body -> 'items') AS e(value)
  WHERE i.label = 'accounting_hidden' AND e.value ->> 'id' <> 'e8500000-0000-4000-8000-000000000025'
    AND e.value IS DISTINCT FROM (SELECT a.item FROM pr8_accounting_items AS a WHERE a.id::text = e.value ->> 'id')),
  0::bigint, '(c) the other entries are unaffected');

-- The inventory writes nothing.
SELECT is((SELECT count(*) FROM public.subsidy_item_conversions WHERE subsidy_item_id::text LIKE 'e85%'), 0::bigint,
  'the inventory wrote no conversion row');

SELECT * FROM finish();
ROLLBACK;
