-- pgTAP: Issue #90 PR4b. get_budget_usage aggregates legacy and linked
-- subsidy items (spec section 5.5 scenarios) and keeps its access preamble.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT no_plan();

-- Actors: 01 会計, 02 member (non-member of the team group), 03 Tier 7,
-- 04 password-pending 会計.
INSERT INTO auth.users (id, email) VALUES
  ('f9040000-0000-4000-8000-000000000001', 'pr4-usage-accounting@example.test'),
  ('f9040000-0000-4000-8000-000000000002', 'pr4-usage-member@example.test'),
  ('f9040000-0000-4000-8000-000000000003', 'pr4-usage-tier7@example.test');
INSERT INTO public.profiles (id, name, student_number, grade)
SELECT u.id, 'PR4 usage ' || right(u.id::text, 2), '99043' || right(u.id::text, 2), 1
FROM auth.users AS u
WHERE u.id::text LIKE 'f9040000-0000-4000-8000-%'
ON CONFLICT (id) DO NOTHING;
INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('f9040100-0000-4000-8000-000000000001', '会計', 'accounting', NULL),
  ('f9040100-0000-4000-8000-000000000002', 'PR4 usage general', 'general', NULL),
  ('f9040100-0000-4000-8000-000000000003', '仮部員', 'general', NULL)
ON CONFLICT (id) DO NOTHING;
INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('f9040000-0000-4000-8000-000000000001', 'f9040100-0000-4000-8000-000000000001'),
  ('f9040000-0000-4000-8000-000000000002', 'f9040100-0000-4000-8000-000000000002'),
  ('f9040000-0000-4000-8000-000000000003', 'f9040100-0000-4000-8000-000000000003');

INSERT INTO public.fiscal_years (year, start_date, end_date, is_current) VALUES
  (2090, DATE '2090-04-01', DATE '2091-03-31', false),
  (2091, DATE '2091-04-01', DATE '2092-03-31', false);

-- One group per scenario so that each result row is isolated.
INSERT INTO public.accounting_groups (id, name, type)
SELECT ('f9040200-0000-4000-8000-0000000000' || g.code)::uuid, 'PR4 usage ' || g.label, g.type
FROM (VALUES
  ('01', 'A1', 'general'), ('02', 'A2', 'general'), ('03', 'A3', 'general'),
  ('11', 'U1', 'general'), ('12', 'U2', 'general'), ('13', 'U3', 'general'),
  ('14', 'U4', 'general'), ('15', 'U5', 'general'), ('16', 'U6', 'general'),
  ('17', 'U7', 'general'),
  ('21', 'L1', 'general'), ('22', 'L2', 'general'), ('23', 'L3', 'general'),
  ('24', 'L4', 'general'), ('25', 'L5', 'general'), ('26', 'L6', 'general'),
  ('27', 'L7', 'general'),
  ('31', 'M1', 'general'), ('41', 'parity', 'general'), ('51', 'restricted', 'team')
) AS g(code, label, type);

-- Items: id suffix = group code + two-digit item number.
INSERT INTO public.subsidy_items (
  id, category, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, approved_amount, actual_amount, justification, status,
  ledger_mode, deleted_at
)
SELECT ('f9040400-0000-4000-8000-0000000' || i.code)::uuid, 'activity', 'equipment',
  ('f9040200-0000-4000-8000-0000000000' || left(i.code, 2))::uuid,
  'f9040000-0000-4000-8000-000000000002', i.fy, 'item ' || i.code, 5000,
  i.approved, i.actual, 'reason', i.status::public.subsidy_status, i.mode,
  CASE WHEN i.deleted THEN now() END
FROM (VALUES
  ('01001', 2091, 1500, 1200, 'approved', 'legacy_virtual', false),
  ('02001', 2091, 750, 600, 'receipt_received', 'legacy_virtual', false),
  ('03001', 2091, 800, 1000, 'paid', 'legacy_virtual', false),
  ('11001', 2091, 2000, 2198, 'unexecuted', 'legacy_virtual', false),
  ('12001', 2091, 2000, 0, 'unexecuted', 'legacy_virtual', false),
  ('13001', 2091, 2000, NULL, 'unexecuted', 'legacy_virtual', false),
  ('14001', 2091, 2000, 500, 'unexecuted', 'legacy_virtual', false),
  ('15001', 2091, 2000, 0, 'unexecuted', 'legacy_virtual', false),
  ('16001', 2090, 2000, 900, 'unexecuted', 'legacy_virtual', false),
  ('17001', 2091, 2000, 900, 'unexecuted', 'legacy_virtual', true),
  ('21001', 2091, 4000, 5000, 'approved', 'linked', false),
  ('22001', 2091, 8000, 0, 'approved', 'linked', false),
  ('22002', 2091, 6000, 0, 'approved', 'linked', false),
  ('23001', 2091, 8000, 0, 'approved', 'linked', false),
  ('23002', 2091, 6000, 0, 'approved', 'linked', false),
  ('24001', 2091, 6000, 0, 'approved', 'linked', false),
  ('25001', 2091, 6000, 0, 'approved', 'linked', false),
  ('26001', 2091, 6000, 0, 'approved', 'linked', false),
  ('27001', 2091, 6000, 0, 'unexecuted', 'linked', false),
  ('31001', 2091, 1500, 1200, 'approved', 'legacy_virtual', false),
  ('31002', 2091, 2000, 2198, 'unexecuted', 'legacy_virtual', false),
  ('31003', 2091, 8000, 0, 'approved', 'linked', false),
  ('31004', 2091, 6000, 0, 'approved', 'linked', false),
  ('41001', 2091, 200, 100, 'approved', 'legacy_virtual', false),
  ('41002', 2091, 400, 300, 'receipt_received', 'legacy_virtual', false),
  ('41003', 2091, 600, 500, 'receipt_submitted', 'legacy_virtual', false),
  ('41004', 2091, 800, 700, 'paid', 'legacy_virtual', false),
  ('41005', 2091, 1000, 900, 'unexecuted', 'legacy_virtual', false),
  ('41006', 2091, 50, 0, 'unexecuted', 'legacy_virtual', false),
  ('41007', 2091, 1, 1, 'rejected', 'legacy_virtual', false),
  ('41008', 2091, NULL, 0, 'pending', 'legacy_virtual', false),
  ('51001', 2091, 1500, 1200, 'approved', 'legacy_virtual', false)
) AS i(code, fy, approved, actual, status, mode, deleted);

-- Transactions: id suffix = group code + two-digit number.
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, approval_status, created_by, transaction_kind, subsidy_item_id
)
SELECT ('f9040500-0000-4000-8000-0000000' || t.code)::uuid, DATE '2091-05-01', t.amount,
  'tx ' || t.code, ('f9040200-0000-4000-8000-0000000000' || left(t.code, 2))::uuid, t.fy,
  (SELECT id FROM public.financial_accounts WHERE name = '金庫' LIMIT 1),
  t.status::public.approval_status, 'f9040000-0000-4000-8000-000000000002', t.kind,
  t.item::uuid
FROM (VALUES
  ('03001', 2091, -1000, 'refunded', 'expense', 'f9040400-0000-4000-8000-000000003001'),
  ('14001', 2091, -500, 'refunded', 'expense', 'f9040400-0000-4000-8000-000000014001'),
  ('15001', 2091, -700, 'refunded', 'expense', 'f9040400-0000-4000-8000-000000015001'),
  ('22001', 2091, -12000, 'approved', 'expense', NULL),
  ('23001', 2091, -12000, 'refunded', 'expense', NULL),
  ('24001', 2091, 6000, 'pending', 'income', NULL),
  ('25001', 2091, 6000, 'received', 'income', NULL),
  ('26001', 2091, -12000, 'rejected', 'expense', NULL),
  ('27001', 2091, -3000, 'refunded', 'expense', NULL),
  ('31001', 2091, -12000, 'approved', 'expense', NULL),
  ('41001', 2091, -700, 'refunded', 'expense', 'f9040400-0000-4000-8000-000000041004'),
  ('41002', 2091, -50, 'pending', 'expense', NULL),
  ('41003', 2091, -60, 'refunded', 'expense', NULL),
  ('41004', 2091, 70, 'approved', 'income', NULL),
  ('41005', 2091, 80, 'rejected', 'income', NULL),
  ('41006', 2091, -90, 'receipt_received', 'expense', NULL),
  ('41007', 2091, -110, 'accepted', 'expense', NULL),
  ('41008', 2091, -30, 'refunded', 'transfer', NULL)
) AS t(code, fy, amount, status, kind, item);

INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by) VALUES
  ('f9040400-0000-4000-8000-000000022001', 'f9040500-0000-4000-8000-000000022001', 'purchase', 7000, 'f9040000-0000-4000-8000-000000000001'),
  ('f9040400-0000-4000-8000-000000022002', 'f9040500-0000-4000-8000-000000022001', 'purchase', 5000, 'f9040000-0000-4000-8000-000000000001'),
  ('f9040400-0000-4000-8000-000000023001', 'f9040500-0000-4000-8000-000000023001', 'purchase', 7000, 'f9040000-0000-4000-8000-000000000001'),
  ('f9040400-0000-4000-8000-000000023002', 'f9040500-0000-4000-8000-000000023001', 'purchase', 5000, 'f9040000-0000-4000-8000-000000000001'),
  ('f9040400-0000-4000-8000-000000024001', 'f9040500-0000-4000-8000-000000024001', 'grant', 6000, 'f9040000-0000-4000-8000-000000000001'),
  ('f9040400-0000-4000-8000-000000025001', 'f9040500-0000-4000-8000-000000025001', 'grant', 6000, 'f9040000-0000-4000-8000-000000000001'),
  ('f9040400-0000-4000-8000-000000026001', 'f9040500-0000-4000-8000-000000026001', 'purchase', 12000, 'f9040000-0000-4000-8000-000000000001'),
  ('f9040400-0000-4000-8000-000000027001', 'f9040500-0000-4000-8000-000000027001', 'purchase', 3000, 'f9040000-0000-4000-8000-000000000001'),
  ('f9040400-0000-4000-8000-000000031003', 'f9040500-0000-4000-8000-000000031001', 'purchase', 7000, 'f9040000-0000-4000-8000-000000000001'),
  ('f9040400-0000-4000-8000-000000031004', 'f9040500-0000-4000-8000-000000031001', 'purchase', 5000, 'f9040000-0000-4000-8000-000000000001');
SELECT lives_ok($$SET CONSTRAINTS ALL IMMEDIATE$$, 'scenario links satisfy the invariants');
SET CONSTRAINTS ALL DEFERRED;

CREATE FUNCTION pg_temp.pr4_usage(p_group_code text, p_fy integer)
RETURNS text
LANGUAGE sql
AS $$
  SELECT COALESCE((
    SELECT u.expenses || '/' || u.pending || '/' || u.income
    FROM public.get_budget_usage(p_fy) AS u
    WHERE u.accounting_group_id = ('f9040200-0000-4000-8000-0000000000' || p_group_code)::uuid
  ), '0/0/0');
$$;
GRANT EXECUTE ON FUNCTION pg_temp.pr4_usage(text, integer) TO authenticated;

-- ---------------------------------------------------------------------------
-- Scenarios (expenses / pending / income), called as 会計
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT is(pg_temp.pr4_usage('01', 2091), '1200/0/1500', 'A1: approved legacy item is unchanged');
SELECT is(pg_temp.pr4_usage('02', 2091), '600/0/750', 'A2: receipt_received legacy item is unchanged');
SELECT is(pg_temp.pr4_usage('03', 2091), '1000/0/800', 'A3: paid legacy item hides its FK transaction');
SELECT is(pg_temp.pr4_usage('11', 2091), '2198/0/0', 'U1: 未執行 with actual > 0 counts the actual, no income');
SELECT is(pg_temp.pr4_usage('12', 2091), '0/0/0', 'U2: 未執行 with actual 0 counts nothing');
SELECT is(pg_temp.pr4_usage('13', 2091), '0/0/0', 'U3: 未執行 with actual NULL counts nothing');
SELECT is(pg_temp.pr4_usage('14', 2091), '500/0/0', 'U4: 未執行 FK transaction is hidden when the virtual row replaces it');
SELECT is(pg_temp.pr4_usage('15', 2091), '700/0/0', 'U5: 未執行 FK transaction is shown when no virtual row exists');
SELECT is(pg_temp.pr4_usage('16', 2090), '900/0/0', 'U6: 未執行 in a past fiscal year is counted in that year');
SELECT is(pg_temp.pr4_usage('16', 2091), '0/0/0', 'U6: the past-year item does not leak into another year');
SELECT is(pg_temp.pr4_usage('17', 2091), '0/0/0', 'U7: soft-deleted 未執行 item counts nothing');
SELECT is(pg_temp.pr4_usage('21', 2091), '0/0/0', 'L1: linked item without links produces no virtual rows');
SELECT is(pg_temp.pr4_usage('22', 2091), '0/12000/0', 'L2: a receipt split across two items is counted once');
SELECT is(pg_temp.pr4_usage('23', 2091), '12000/0/0', 'L3: refunded split purchase is executed once');
SELECT is(pg_temp.pr4_usage('24', 2091), '0/0/0', 'L4: pending grant income is not counted');
SELECT is(pg_temp.pr4_usage('25', 2091), '0/0/6000', 'L5: received grant income is counted');
SELECT is(pg_temp.pr4_usage('26', 2091), '0/0/0', 'L6: rejected linked purchase counts nothing');
SELECT is(pg_temp.pr4_usage('27', 2091), '3000/0/0', 'L7: purchase of a linked 未執行 item is an ordinary expense');
SELECT is(pg_temp.pr4_usage('31', 2091), '3398/12000/1500', 'M1: legacy, 未執行 and linked rows add up in one group');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Legacy parity against the 20261204180000 formula
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE pr4_old_usage ON COMMIT DROP AS
WITH processed_subsidy_ids AS (
  SELECT si.id FROM public.subsidy_items AS si
  WHERE si.fiscal_year_id = 2091
    AND si.status IN ('approved', 'receipt_received', 'receipt_submitted', 'paid')
    AND si.deleted_at IS NULL
), subsidy_related_tx AS (
  SELECT DISTINCT ON (t.subsidy_item_id) t.subsidy_item_id, t.accounting_group_id
  FROM public.transactions AS t
  WHERE t.fiscal_year_id = 2091 AND t.subsidy_item_id IS NOT NULL
    AND t.deleted_at IS NULL
  ORDER BY t.subsidy_item_id, t.created_at ASC
), tx_rows AS (
  SELECT t.accounting_group_id, t.approval_status::text AS approval_status, t.amount
  FROM public.transactions AS t
  WHERE t.fiscal_year_id = 2091 AND t.deleted_at IS NULL
    AND t.transaction_kind <> 'transfer'
    AND (t.subsidy_item_id IS NULL OR t.subsidy_item_id NOT IN (SELECT id FROM processed_subsidy_ids))
), subsidy_expense_rows AS (
  SELECT COALESCE(rt.accounting_group_id, si.accounting_group_id) AS accounting_group_id,
    'refunded'::text AS approval_status, -si.actual_amount AS amount
  FROM public.subsidy_items AS si LEFT JOIN subsidy_related_tx AS rt ON rt.subsidy_item_id = si.id
  WHERE si.fiscal_year_id = 2091
    AND si.status IN ('approved', 'receipt_received', 'receipt_submitted', 'paid')
    AND si.deleted_at IS NULL AND COALESCE(si.actual_amount, 0) > 0
), subsidy_income_rows AS (
  SELECT COALESCE(rt.accounting_group_id, si.accounting_group_id) AS accounting_group_id,
    CASE WHEN si.status = 'paid' THEN 'refunded' ELSE 'approved' END::text AS approval_status,
    si.approved_amount AS amount
  FROM public.subsidy_items AS si LEFT JOIN subsidy_related_tx AS rt ON rt.subsidy_item_id = si.id
  WHERE si.fiscal_year_id = 2091
    AND si.status IN ('approved', 'receipt_received', 'receipt_submitted', 'paid')
    AND si.deleted_at IS NULL AND COALESCE(si.approved_amount, 0) > 0
), all_rows AS (
  SELECT * FROM tx_rows UNION ALL
  SELECT * FROM subsidy_expense_rows UNION ALL
  SELECT * FROM subsidy_income_rows
)
SELECT ar.accounting_group_id,
  COALESCE(SUM(CASE WHEN ar.approval_status IN ('refunded', 'receipt_received', 'received') AND ar.amount < 0 THEN ABS(ar.amount) ELSE 0 END), 0)::numeric AS expenses,
  COALESCE(SUM(CASE WHEN ar.approval_status IN ('pending', 'accepted', 'approved') AND ar.amount < 0 THEN ABS(ar.amount) ELSE 0 END), 0)::numeric AS pending,
  COALESCE(SUM(CASE WHEN ar.amount > 0 AND ar.approval_status NOT IN ('rejected') THEN ar.amount ELSE 0 END), 0)::numeric AS income
FROM all_rows AS ar
WHERE ar.accounting_group_id = 'f9040200-0000-4000-8000-000000000041'
GROUP BY ar.accounting_group_id;
GRANT SELECT ON pr4_old_usage TO authenticated;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT is(
  (SELECT u.pending || '/' || u.income FROM public.get_budget_usage(2091) AS u
   WHERE u.accounting_group_id = 'f9040200-0000-4000-8000-000000000041'),
  (SELECT o.pending || '/' || o.income FROM pr4_old_usage AS o),
  'parity: pending and income equal the pre-PR4 formula for legacy items'
);
SELECT is(
  (SELECT u.expenses FROM public.get_budget_usage(2091) AS u
   WHERE u.accounting_group_id = 'f9040200-0000-4000-8000-000000000041')
  - (SELECT o.expenses FROM pr4_old_usage AS o),
  900::numeric,
  'parity: expenses differ from the pre-PR4 formula by exactly the 未執行 actual > 0 sum'
);
SELECT is(
  pg_temp.pr4_usage('41', 2091),
  '2650/160/2070',
  'parity: absolute legacy totals for the all-status fixture'
);
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Access preamble unchanged
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated"}', true);
SELECT throws_ok($$SELECT * FROM public.get_budget_usage(2091)$$, '42501', 'Budget visibility permission required', 'a null UID is refused');
SELECT set_config('request.jwt.claims',
  '{"sub":"f9040000-0000-4000-8000-000000000001","role":"authenticated","app_metadata":{"must_change_password":true,"temp_password_expires_at":"2999-01-01T00:00:00Z"}}', true);
SELECT throws_ok($$SELECT * FROM public.get_budget_usage(2091)$$, '42501', 'Password change required', 'a password-pending caller is refused');
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000003","role":"authenticated"}', true);
SELECT throws_ok($$SELECT * FROM public.get_budget_usage(2091)$$, '42501', 'Tier 7 users cannot read budget aggregates', 'Tier 7 is refused');
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT is(
  (SELECT count(*) FROM public.get_budget_usage(2091) AS u
   WHERE u.accounting_group_id = 'f9040200-0000-4000-8000-000000000051'),
  0::bigint,
  'a restricted group is omitted for a non-member'
);
SELECT is(pg_temp.pr4_usage('01', 2091), '1200/0/1500', 'an open group is returned to a member');
SELECT set_config('request.jwt.claims', '{"sub":"f9040000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT is(pg_temp.pr4_usage('51', 2091), '1200/0/1500', 'the restricted group is returned to 会計');
RESET ROLE;
SELECT ok(NOT has_function_privilege('anon', 'public.get_budget_usage(integer)', 'EXECUTE'), 'anon has no EXECUTE');
SELECT ok(
  (SELECT p.prosecdef AND p.provolatile = 's'
     AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
     AND p.proconfig = ARRAY['search_path=""']::text[]
   FROM pg_catalog.pg_proc AS p WHERE p.oid = 'public.get_budget_usage(integer)'::regprocedure),
  'get_budget_usage stays a stable postgres-owned definer with an empty search_path'
);

SELECT * FROM finish();
ROLLBACK;
