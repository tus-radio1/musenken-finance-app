-- pgTAP: Issue #215 PR B2. public.unlink_subsidy_purchase removes every
-- subsidy link of a 経費申請 so that it becomes an ordinary expense again.
-- Design: .claude/docs/plans/issue-215-pr-b-applicant-link.md, addendum A.2.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT no_plan();

-- ---------------------------------------------------------------------------
-- Helpers (session-local)
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.act(p_user uuid, p_extra jsonb DEFAULT '{}'::jsonb)
RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims',
    (jsonb_build_object('sub', p_user, 'role', 'authenticated') || p_extra)::text, true);
$$;
-- Expected-items payload for the items currently linked (purchase role) to a
-- transaction, and for an explicit list of items.
CREATE FUNCTION pg_temp.exl(p_tx uuid)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object('id', si.id, 'status', si.status, 'version', si.version)
    ORDER BY si.id), '[]'::jsonb)
  FROM public.subsidy_items AS si
  WHERE si.id IN (SELECT l.subsidy_item_id FROM public.subsidy_item_links AS l
                  WHERE l.transaction_id = p_tx AND l.role = 'purchase');
$$;
CREATE FUNCTION pg_temp.txv(p_id uuid)
RETURNS integer LANGUAGE sql SECURITY DEFINER AS $$
  SELECT t.version FROM public.transactions AS t WHERE t.id = p_id;
$$;
CREATE FUNCTION pg_temp.item(p_n integer)
RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('e2170000-0000-4000-8000-0000000000' || lpad(p_n::text, 2, '0'))::uuid;
$$;
CREATE FUNCTION pg_temp.tx(p_prefix text, p_n integer)
RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('e2176000-0000-4000-8000-' || p_prefix || lpad(p_n::text, 2, '0'))::uuid;
$$;
-- Unlinks on the current transaction version and the current item expectations.
CREATE FUNCTION pg_temp.unl(p_tx uuid, p_reason text DEFAULT NULL)
RETURNS jsonb LANGUAGE sql AS $$
  SELECT public.unlink_subsidy_purchase(p_tx, pg_temp.txv(p_tx), pg_temp.exl(p_tx), p_reason);
$$;
CREATE FUNCTION pg_temp.nlinks(p_tx uuid)
RETURNS bigint LANGUAGE sql SECURITY DEFINER AS $$
  SELECT count(*) FROM public.subsidy_item_links AS l WHERE l.transaction_id = p_tx;
$$;
CREATE FUNCTION pg_temp.audit_rows(p_tx uuid)
RETURNS bigint LANGUAGE sql SECURITY DEFINER AS $$
  SELECT count(*) FROM public.audit_logs AS a
  WHERE a.record_id = p_tx::text AND a.source = 'db_rpc'
    AND a.new_data -> '_rpc' ->> 'name' = 'unlink_subsidy_purchase';
$$;
CREATE FUNCTION pg_temp.audit_rpc(p_tx uuid)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT a.new_data -> '_rpc' FROM public.audit_logs AS a
  WHERE a.record_id = p_tx::text AND a.source = 'db_rpc'
    AND a.new_data -> '_rpc' ->> 'name' = 'unlink_subsidy_purchase'
  ORDER BY a.changed_at DESC LIMIT 1;
$$;

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------
-- Users: 01 applicant A, 02 会計, 03 admin, 04 applicant B, 05 Tier 7 + 会計.
INSERT INTO auth.users (id, email)
SELECT ('e2170000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid,
       'i215u-user-' || n || '@example.test'
FROM generate_series(1, 5) AS n;
INSERT INTO public.profiles (id, name, student_number, grade)
SELECT u.id, 'I215U ' || right(u.id::text, 2), '99217' || right(u.id::text, 2), 2
FROM auth.users AS u
WHERE u.id::text LIKE 'e2170000-0000-4000-8000-%'
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.accounting_groups (id, name, type) VALUES
  ('e2173000-0000-4000-8000-000000000001', 'I215U group G', 'general');
INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('e2171000-0000-4000-8000-000000000001', 'I215U member', 'general', NULL),
  ('e2171000-0000-4000-8000-000000000002', '会計', 'accounting', NULL),
  ('e2171000-0000-4000-8000-000000000003', 'I215U admin', 'admin', NULL),
  ('e2171000-0000-4000-8000-000000000004', '仮部員', 'general', NULL);
INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('e2170000-0000-4000-8000-000000000001', 'e2171000-0000-4000-8000-000000000001'),
  ('e2170000-0000-4000-8000-000000000002', 'e2171000-0000-4000-8000-000000000002'),
  ('e2170000-0000-4000-8000-000000000003', 'e2171000-0000-4000-8000-000000000003'),
  ('e2170000-0000-4000-8000-000000000004', 'e2171000-0000-4000-8000-000000000001'),
  ('e2170000-0000-4000-8000-000000000005', 'e2171000-0000-4000-8000-000000000002'),
  ('e2170000-0000-4000-8000-000000000005', 'e2171000-0000-4000-8000-000000000004');

UPDATE public.fiscal_years SET is_current = false WHERE is_current;
INSERT INTO public.fiscal_years (year, start_date, end_date, is_current) VALUES
  (2096, DATE '2096-04-01', DATE '2097-03-31', false),
  (2097, DATE '2097-04-01', DATE '2098-03-31', true);
INSERT INTO public.financial_accounts (id, name, type, is_active, display_order) VALUES
  ('e2177000-0000-4000-8000-000000000001', 'I215U cash', 'cash', true, -1000);

-- Items (group G, FY 2097, applicant A, linked mode unless noted):
--  1 受付中  2 受付済  3 申請中  4 審査通過  5 却下  6 申請拒否  7 未執行
--  8 領収書受領済  9 領収書提出済 (filing lock)  10 受領済  11 審査通過 + filing lock
--  12 B's 受付中 item  13 A's 受付中 item of the past FY 2096
INSERT INTO public.subsidy_items (
  id, category, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, approved_amount, justification, status, ledger_mode,
  filing_locked
)
SELECT pg_temp.item(v.n),
  'activity', 'equipment', 'e2173000-0000-4000-8000-000000000001'::uuid, v.applicant::uuid, v.fy,
  'I215U item ' || v.n, 10000, 8000, 'r', v.status::public.subsidy_status, 'linked', v.locked
FROM (VALUES
  (1, 'e2170000-0000-4000-8000-000000000001', 2097, 'pending', false),
  (2, 'e2170000-0000-4000-8000-000000000001', 2097, 'accounting_received', false),
  (3, 'e2170000-0000-4000-8000-000000000001', 2097, 'application_in_progress', false),
  (4, 'e2170000-0000-4000-8000-000000000001', 2097, 'approved', false),
  (5, 'e2170000-0000-4000-8000-000000000001', 2097, 'rejected', false),
  (6, 'e2170000-0000-4000-8000-000000000001', 2097, 'application_rejected', false),
  (7, 'e2170000-0000-4000-8000-000000000001', 2097, 'unexecuted', false),
  (8, 'e2170000-0000-4000-8000-000000000001', 2097, 'receipt_received', false),
  (9, 'e2170000-0000-4000-8000-000000000001', 2097, 'receipt_submitted', true),
  (10, 'e2170000-0000-4000-8000-000000000001', 2097, 'paid', false),
  (11, 'e2170000-0000-4000-8000-000000000001', 2097, 'approved', true),
  (12, 'e2170000-0000-4000-8000-000000000004', 2097, 'pending', false),
  (13, 'e2170000-0000-4000-8000-000000000001', 2096, 'pending', false)
) AS v(n, applicant, fy, status, locked);

-- Expenses: every one is a G expense with a receipt, created by A unless noted.
--  prefix 0000000a00 / 0000000b00 / 0000000c00: pending, one link to item n
--  (n = 1..11), probed by the applicant / 会計 / admin.
--  prefix 0000000e00: approved (by 会計), one link to item n, probed by 会計.
--  prefix 0000000d00: single-purpose cases (see the labels below).
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, transaction_kind, approval_status, created_by,
  approved_by, approved_at, receipt_url, deleted_at
)
SELECT v.id, '2097-05-01', v.amount, 'I215U ' || v.label, 'e2173000-0000-4000-8000-000000000001', v.fy,
  'e2177000-0000-4000-8000-000000000001', 'expense', v.status::public.approval_status, v.creator::uuid,
  CASE WHEN v.status IN ('approved', 'refunded', 'rejected')
    THEN 'e2170000-0000-4000-8000-000000000002'::uuid END,
  CASE WHEN v.status IN ('approved', 'refunded', 'rejected') THEN now() END,
  v.creator || '/p.jpg', CASE WHEN v.deleted THEN now() END
FROM (
  SELECT pg_temp.tx(p.prefix, n) AS id, -3000 AS amount, 'matrix ' || p.prefix || n AS label,
    2097 AS fy, p.status, 'e2170000-0000-4000-8000-000000000001' AS creator, false AS deleted
  FROM generate_series(1, 11) AS n,
    (VALUES ('0000000a00', 'pending'), ('0000000b00', 'pending'), ('0000000c00', 'pending'),
            ('0000000e00', 'approved')) AS p(prefix, status)
  UNION ALL
  SELECT pg_temp.tx('0000000d00', d.n), d.amount, d.label, d.fy, d.status, d.creator, d.deleted
  FROM (VALUES
    (1, -6000, 'A pending, items 1 + 5 (postconditions)', 2097, 'pending', 'e2170000-0000-4000-8000-000000000001', false),
    (2, -3000, 'A approved (applicant denied)', 2097, 'approved', 'e2170000-0000-4000-8000-000000000001', false),
    (3, -3000, 'A refunded', 2097, 'refunded', 'e2170000-0000-4000-8000-000000000001', false),
    (4, -3000, 'A rejected', 2097, 'rejected', 'e2170000-0000-4000-8000-000000000001', false),
    (5, -3000, 'B pending (B item)', 2097, 'pending', 'e2170000-0000-4000-8000-000000000004', false),
    (6, -3000, 'A pending, own item 1 + B item 12', 2097, 'pending', 'e2170000-0000-4000-8000-000000000001', false),
    (7, -3000, 'A pending deleted', 2097, 'pending', 'e2170000-0000-4000-8000-000000000001', true),
    (8, -3000, 'A pending, no links', 2097, 'pending', 'e2170000-0000-4000-8000-000000000001', false),
    (9, -3000, 'A pending (stale versions)', 2097, 'pending', 'e2170000-0000-4000-8000-000000000001', false),
    (10, -3000, 'A pending, past-year expense', 2096, 'pending', 'e2170000-0000-4000-8000-000000000001', false),
    (11, -3000, 'A pending, past-year item 13', 2097, 'pending', 'e2170000-0000-4000-8000-000000000001', false),
    (12, -6000, '会計 approved, items 1 + 2 (postconditions)', 2097, 'approved', 'e2170000-0000-4000-8000-000000000001', false),
    (13, -3000, 'A approved (reason required)', 2097, 'approved', 'e2170000-0000-4000-8000-000000000001', false),
    (14, -3000, 'A refunded (consult)', 2097, 'refunded', 'e2170000-0000-4000-8000-000000000001', false),
    (15, -3000, 'A rejected (state invalid)', 2097, 'rejected', 'e2170000-0000-4000-8000-000000000001', false),
    (16, -3000, 'A pending (flag off)', 2097, 'pending', 'e2170000-0000-4000-8000-000000000001', false),
    (17, -3000, 'A pending (Tier 7)', 2097, 'pending', 'e2170000-0000-4000-8000-000000000001', false),
    (18, -3000, 'A pending (past-year admin)', 2096, 'pending', 'e2170000-0000-4000-8000-000000000001', false),
    (19, -3000, 'A pending (plain edit afterwards)', 2097, 'pending', 'e2170000-0000-4000-8000-000000000001', false),
    (20, -3000, 'A pending (reason on a pending one)', 2097, 'pending', 'e2170000-0000-4000-8000-000000000001', false),
    (21, -3000, 'A pending (invalid input)', 2097, 'pending', 'e2170000-0000-4000-8000-000000000001', false),
    (22, -3000, 'A pending (wrong role: unrelated member)', 2097, 'pending', 'e2170000-0000-4000-8000-000000000001', false)
  ) AS d(n, amount, label, fy, status, creator, deleted)
) AS v;

-- Links that exist before the tests (purchase role).
INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
SELECT pg_temp.item(n), pg_temp.tx(p.prefix, n), 'purchase', 1000,
  'e2170000-0000-4000-8000-000000000002'
FROM generate_series(1, 11) AS n,
  (VALUES ('0000000a00'), ('0000000b00'), ('0000000c00'), ('0000000e00')) AS p(prefix);
INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
SELECT pg_temp.item(v.item), pg_temp.tx('0000000d00', v.tx), 'purchase', v.amount,
  'e2170000-0000-4000-8000-000000000002'
FROM (VALUES
  (1, 1, 2000), (5, 1, 1000),
  (1, 2, 1000), (1, 3, 1000), (1, 4, 1000), (12, 5, 1000),
  (1, 6, 1000), (12, 6, 1000), (1, 7, 1000),
  (1, 9, 1000), (1, 10, 1000), (13, 11, 1000),
  (1, 12, 2000), (2, 12, 1000),
  (1, 13, 1000), (1, 14, 1000), (1, 15, 1000), (1, 16, 1000), (1, 17, 1000),
  (13, 18, 1000), (1, 19, 1000), (1, 20, 1000), (1, 21, 1000), (1, 22, 1000)
) AS v(item, tx, amount);

-- Legacy confirmed purchases (accepted, as the sibling RPCs treat them):
-- 23 accepted + approver (会計 unlinks), 24 accepted without approver (not
-- confirmed), 25 accepted + approver (applicant denied), 26 accepted + approver
-- created by 会計 itself (self-involved).
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, transaction_kind, approval_status, created_by,
  approved_by, approved_at, receipt_url
)
SELECT pg_temp.tx('0000000d00', v.n), '2097-05-01', -3000, 'I215U ' || v.label, 'e2173000-0000-4000-8000-000000000001', 2097,
  'e2177000-0000-4000-8000-000000000001', 'expense', 'accepted', v.creator::uuid,
  CASE WHEN v.approved THEN 'e2170000-0000-4000-8000-000000000002'::uuid END,
  CASE WHEN v.approved THEN now() END, v.creator || '/p.jpg'
FROM (VALUES
  (23, 'accepted with approver', 'e2170000-0000-4000-8000-000000000001', true),
  (24, 'accepted without approver', 'e2170000-0000-4000-8000-000000000001', false),
  (25, 'accepted with approver (applicant denied)', 'e2170000-0000-4000-8000-000000000001', true),
  (26, 'accepted with approver, created by 会計', 'e2170000-0000-4000-8000-000000000002', true)
) AS v(n, label, creator, approved);
INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
SELECT pg_temp.item(1), pg_temp.tx('0000000d00', n), 'purchase', 1000, 'e2170000-0000-4000-8000-000000000002'
FROM generate_series(23, 26) AS n;

UPDATE public.system_config SET value = 'true' WHERE key = 'subsidy_linked_ledger_enabled';
SET CONSTRAINTS ALL IMMEDIATE;

-- ---------------------------------------------------------------------------
-- A. Catalog: function attributes
-- ---------------------------------------------------------------------------
SELECT is(
  (SELECT count(*) FROM pg_catalog.pg_proc AS p JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'unlink_subsidy_purchase'),
  1::bigint, 'exactly one unlink_subsidy_purchase overload exists');
SELECT ok(
  (SELECT p.prosecdef AND p.proconfig @> ARRAY['search_path=""']
     AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
     AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
     AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')
     AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
   FROM pg_catalog.pg_proc AS p JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'unlink_subsidy_purchase'),
  'unlink_subsidy_purchase: definer, empty search path, postgres owner, authenticated only');
SELECT ok(
  NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc AS p JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
    CROSS JOIN LATERAL pg_catalog.aclexplode(COALESCE(p.proacl, pg_catalog.acldefault('f', p.proowner))) AS a
    WHERE n.nspname = 'public' AND p.proname = 'unlink_subsidy_purchase' AND a.grantee = 0),
  'unlink_subsidy_purchase: PUBLIC holds no execute grant');
SELECT throws_ok($$SELECT public.unlink_subsidy_purchase(gen_random_uuid(), 1, '[]'::jsonb, NULL)$$,
  '42501', 'subsidy_auth_required', 'without a session the RPC refuses');

-- ---------------------------------------------------------------------------
-- B. Allow / deny matrix: 11 item states x 4 actor/state combinations
-- ---------------------------------------------------------------------------
-- Every probe runs in its own subtransaction; a success persists (each probe
-- has its own expense), a refusal rolls back and reports its error key.
CREATE FUNCTION pg_temp.probe(p_op text, p_n integer) RETURNS text
LANGUAGE plpgsql AS $$
DECLARE
  v_tx uuid;
BEGIN
  IF p_op = 'applicant_pending' THEN
    PERFORM pg_temp.act('e2170000-0000-4000-8000-000000000001');
    PERFORM pg_temp.unl(pg_temp.tx('0000000a00', p_n));
  ELSIF p_op = 'accounting_pending' THEN
    PERFORM pg_temp.act('e2170000-0000-4000-8000-000000000002');
    PERFORM pg_temp.unl(pg_temp.tx('0000000b00', p_n));
  ELSIF p_op = 'admin_pending' THEN
    PERFORM pg_temp.act('e2170000-0000-4000-8000-000000000003');
    PERFORM pg_temp.unl(pg_temp.tx('0000000c00', p_n));
  ELSIF p_op = 'accounting_approved' THEN
    PERFORM pg_temp.act('e2170000-0000-4000-8000-000000000002');
    PERFORM pg_temp.unl(pg_temp.tx('0000000e00', p_n), '重複のため外す');
  END IF;
  RETURN 'ok';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLERRM;
END;
$$;

CREATE TEMP TABLE i215u_expected(n integer PRIMARY KEY, label text, expected text) ON COMMIT DROP;
INSERT INTO i215u_expected VALUES
  (1, '受付中', 'ok'),
  (2, '受付済', 'ok'),
  (3, '申請中', 'ok'),
  (4, '審査通過', 'ok'),
  (5, '却下', 'ok'),
  (6, '申請拒否', 'ok'),
  (7, '未執行', 'subsidy_transition_consult_required'),
  (8, '領収書受領済', 'subsidy_transition_consult_required'),
  (9, '領収書提出済 (filing lock)', 'subsidy_purchase_locked'),
  (10, '受領済', 'subsidy_purchase_locked'),
  (11, '審査通過 + filing lock', 'subsidy_purchase_locked');
CREATE TEMP TABLE i215u_ops(op text PRIMARY KEY) ON COMMIT DROP;
INSERT INTO i215u_ops VALUES ('applicant_pending'), ('accounting_pending'), ('admin_pending'),
  ('accounting_approved');

GRANT SELECT ON i215u_expected, i215u_ops TO authenticated;
SET LOCAL ROLE authenticated;
CREATE TEMP TABLE i215u_matrix ON COMMIT DROP AS
SELECT e.n, e.label, o.op, e.expected, pg_temp.probe(o.op, e.n) AS got
FROM i215u_expected AS e CROSS JOIN i215u_ops AS o;
RESET ROLE;

SELECT is((SELECT count(*) FROM i215u_matrix), 44::bigint, 'the matrix covers 11 item states x 4 actor/state combinations');
SELECT is(
  (SELECT string_agg(m.op || '/' || m.label || ': ' || m.got || ' (want ' || m.expected || ')', '; ' ORDER BY m.n, m.op)
   FROM i215u_matrix AS m WHERE m.got IS DISTINCT FROM m.expected),
  NULL, 'every item state x actor/state combination matches the allow/deny matrix');
SELECT is(
  (SELECT count(*) FROM i215u_matrix AS m WHERE m.expected = 'ok' AND m.got = 'ok'),
  24::bigint, 'the six working or rejected states accept all four combinations');
SELECT is(
  (SELECT count(*) FROM public.subsidy_item_links AS l
   WHERE l.transaction_id IN (
     SELECT pg_temp.tx(p.prefix, n) FROM generate_series(1, 11) AS n,
       (VALUES ('0000000a00'), ('0000000b00'), ('0000000c00'), ('0000000e00')) AS p(prefix))),
  20::bigint, 'only the refused probes (5 states x 4) kept their link');

-- ---------------------------------------------------------------------------
-- C. Applicant: own pending expense, every item own; postconditions
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('e2170000-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
CREATE FUNCTION pg_temp.usage() RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE((SELECT u.expenses || '/' || u.pending || '/' || u.income
    FROM public.get_budget_usage(2097) AS u
    WHERE u.accounting_group_id = 'e2173000-0000-4000-8000-000000000001'), '0/0/0');
$$;
CREATE FUNCTION pg_temp.wallet() RETURNS text LANGUAGE sql AS $$
  SELECT (SELECT w.balance::text FROM public.get_wallet_balances(2097) AS w
          WHERE w.id = 'e2177000-0000-4000-8000-000000000001');
$$;
CREATE TEMP TABLE i215u_before ON COMMIT DROP AS
SELECT pg_temp.usage() AS usage, pg_temp.wallet() AS wallet;
GRANT SELECT ON i215u_before TO authenticated;
RESET ROLE;
CREATE TEMP TABLE i215u_tx1_before ON COMMIT DROP AS
SELECT t.version, t.subsidy_purchase_revision AS revision, t.amount, t.receipt_url, t.approval_status,
  t.financial_account_id, t.description, t.created_by, t.approved_by, t.approved_at, t.deleted_at,
  pg_temp.exl(t.id) AS expected, (SELECT string_agg(si.id::text || ':' || si.version || ':' || si.purchase_revision, ',' ORDER BY si.id)
   FROM public.subsidy_items AS si WHERE si.id IN (pg_temp.item(1), pg_temp.item(5))) AS item_state
FROM public.transactions AS t WHERE t.id = pg_temp.tx('0000000d00', 1);

SET LOCAL ROLE authenticated;
SELECT pg_temp.act('e2170000-0000-4000-8000-000000000001');
SELECT is((pg_temp.unl(pg_temp.tx('0000000d00', 1)) ->> 'operation'), 'unlink_subsidy_purchase',
  'applicant: unlinking their own pending expense returns the operation name');
RESET ROLE;
SELECT is(pg_temp.nlinks(pg_temp.tx('0000000d00', 1)), 0::bigint, 'applicant: no link of the expense remains');
SELECT is(
  (SELECT t.version FROM public.transactions AS t WHERE t.id = pg_temp.tx('0000000d00', 1)),
  (SELECT b.version + 1 FROM i215u_tx1_before AS b), 'applicant: exactly one transaction version bump');
SELECT is(
  (SELECT t.subsidy_purchase_revision FROM public.transactions AS t WHERE t.id = pg_temp.tx('0000000d00', 1)),
  (SELECT b.revision + 1 FROM i215u_tx1_before AS b), 'applicant: the purchase revision moved once');
SELECT is(
  (SELECT ROW(t.amount, t.receipt_url, t.approval_status, t.financial_account_id, t.description,
              t.created_by, t.approved_by, t.approved_at, t.deleted_at)::text
   FROM public.transactions AS t WHERE t.id = pg_temp.tx('0000000d00', 1)),
  (SELECT ROW(b.amount, b.receipt_url, b.approval_status, b.financial_account_id, b.description,
              b.created_by, b.approved_by, b.approved_at, b.deleted_at)::text FROM i215u_tx1_before AS b),
  'applicant: amount, receipt, status, wallet, description and creator are unchanged');
SELECT is(
  (SELECT string_agg(si.id::text || ':' || si.version || ':' || si.purchase_revision, ',' ORDER BY si.id)
   FROM public.subsidy_items AS si WHERE si.id IN (pg_temp.item(1), pg_temp.item(5))),
  (SELECT string_agg(split_part(x, ':', 1) || ':' || (split_part(x, ':', 2)::integer + 1) || ':' || (split_part(x, ':', 3)::integer + 1), ',' ORDER BY split_part(x, ':', 1))
   FROM (SELECT unnest(string_to_array(b.item_state, ',')) AS x FROM i215u_tx1_before AS b) AS s),
  'applicant: each affected item moved one version and one purchase revision');
SELECT is(
  (SELECT string_agg(si.status::text, ',' ORDER BY si.id)
   FROM public.subsidy_items AS si WHERE si.id IN (pg_temp.item(1), pg_temp.item(5))),
  'pending,rejected', 'applicant: the item statuses did not change');
SELECT is(pg_temp.audit_rows(pg_temp.tx('0000000d00', 1)), 1::bigint, 'applicant: exactly one audit row');
SELECT is(
  (SELECT ROW(r ->> 'actor_scope', r ->> 'approval_preserved', r ->> 'reason')::text FROM pg_temp.audit_rpc(pg_temp.tx('0000000d00', 1)) AS r),
  ROW('owner', 'false', NULL)::text, 'applicant: audit scope is owner, approval not preserved, no reason');
SELECT is((SELECT r ->> 'self_involved' FROM pg_temp.audit_rpc(pg_temp.tx('0000000d00', 1)) AS r), 'true',
  'applicant: unlinking their own expense is flagged self_involved');
SELECT is(
  (SELECT jsonb_array_length(r -> 'removed_allocations') || '/' || jsonb_array_length(r -> 'items_before') || '/' || jsonb_array_length(r -> 'items_after')
   FROM pg_temp.audit_rpc(pg_temp.tx('0000000d00', 1)) AS r),
  '2/2/2', 'applicant: the audit row carries the removed breakdown and the item states');
SELECT is(
  (SELECT (r -> 'removed_allocations' -> 0 ->> 'allocated_amount') || '+' || (r -> 'removed_allocations' -> 1 ->> 'allocated_amount')
   FROM pg_temp.audit_rpc(pg_temp.tx('0000000d00', 1)) AS r),
  '2000+1000', 'applicant: the removed amounts are recorded per item');
SELECT is(
  (SELECT jsonb_array_length(a.old_data -> 'allocations') || '->' || jsonb_array_length(a.new_data -> 'allocations')
   FROM public.audit_logs AS a
   WHERE a.record_id = pg_temp.tx('0000000d00', 1)::text AND a.source = 'db_rpc'
     AND a.new_data -> '_rpc' ->> 'name' = 'unlink_subsidy_purchase'),
  '2->0', 'applicant: the audit old and new data show the breakdown going to none');

SELECT pg_temp.act('e2170000-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT is(pg_temp.usage(), (SELECT b.usage FROM i215u_before AS b), 'applicant unlink: get_budget_usage is unchanged');
SELECT is(pg_temp.wallet(), (SELECT b.wallet FROM i215u_before AS b), 'applicant unlink: get_wallet_balances is unchanged');
RESET ROLE;

-- Repeating the call finds no links.
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('e2170000-0000-4000-8000-000000000001');
SELECT throws_ok($$SELECT public.unlink_subsidy_purchase(pg_temp.tx('0000000d00', 1), 2, '[]'::jsonb, NULL)$$,
  'P0002', 'subsidy_purchase_not_found', 'a repeated unlink is not found (the app reloads)');

-- ---------------------------------------------------------------------------
-- D. Applicant denials
-- ---------------------------------------------------------------------------
SELECT throws_ok(format($$SELECT public.unlink_subsidy_purchase(%L, pg_temp.txv(%L), pg_temp.exl(%L), NULL)$$, t.id, t.id, t.id),
  t.code, t.msg, t.label)
FROM (VALUES
  (pg_temp.tx('0000000d00', 2), '42501', 'subsidy_purchase_permission_denied', 'applicant cannot unlink their own approved expense'),
  (pg_temp.tx('0000000d00', 3), '42501', 'subsidy_purchase_permission_denied', 'applicant cannot unlink their own refunded expense'),
  (pg_temp.tx('0000000d00', 4), '42501', 'subsidy_purchase_permission_denied', 'applicant cannot unlink their own rejected expense'),
  (pg_temp.tx('0000000d00', 6), '42501', 'subsidy_purchase_permission_denied', 'applicant cannot unlink an expense that includes another member''s item'),
  (pg_temp.tx('0000000d00', 7), 'P0002', 'subsidy_purchase_not_found', 'a deleted expense is not found'),
  (pg_temp.tx('0000000d00', 8), 'P0002', 'subsidy_purchase_not_found', 'an expense without links is not found'),
  (pg_temp.tx('0000000d00', 10), '42501', 'subsidy_past_year_denied', 'applicant cannot unlink a past-year expense'),
  (pg_temp.tx('0000000d00', 11), '42501', 'subsidy_past_year_denied', 'applicant cannot unlink an expense linked to a past-year item')
) AS t(id, code, msg, label);
SELECT throws_ok($$SELECT public.unlink_subsidy_purchase(pg_temp.tx('0000000d00', 2), 99, pg_temp.exl(pg_temp.tx('0000000d00', 2)), NULL)$$,
  '55000', 'subsidy_purchase_conflict',
  'a stale version conflicts before the owner gate answers (the expense was decided after the applicant read it)');
SELECT throws_ok($$SELECT public.unlink_subsidy_purchase(gen_random_uuid(), 1, '[]'::jsonb, NULL)$$,
  'P0002', 'subsidy_purchase_not_found', 'a missing expense is not found');
SELECT throws_ok($$SELECT public.unlink_subsidy_purchase(NULL, 1, '[]'::jsonb, NULL)$$,
  '22023', 'subsidy_invalid_input', 'a null transaction id is invalid input');
SELECT throws_ok($$SELECT public.unlink_subsidy_purchase(pg_temp.tx('0000000d00', 21), 0, pg_temp.exl(pg_temp.tx('0000000d00', 21)), NULL)$$,
  '22023', 'subsidy_invalid_input', 'a non-positive version is invalid input');
SELECT throws_ok($$SELECT public.unlink_subsidy_purchase(pg_temp.tx('0000000d00', 21), pg_temp.txv(pg_temp.tx('0000000d00', 21)), 'null'::jsonb, NULL)$$,
  '22023', 'subsidy_invalid_input', 'non-array expected items are invalid input');
SELECT throws_ok($$SELECT pg_temp.unl(pg_temp.tx('0000000d00', 21), repeat('x', 1001))$$,
  '22023', 'subsidy_invalid_input', 'a reason over 1000 characters is invalid input');
-- Stale expectations.
SELECT throws_ok($$SELECT public.unlink_subsidy_purchase(pg_temp.tx('0000000d00', 9), pg_temp.txv(pg_temp.tx('0000000d00', 9)),
    jsonb_build_array(jsonb_build_object('id', pg_temp.item(1), 'status', 'pending', 'version', 99)), NULL)$$,
  '55000', 'subsidy_status_conflict', 'a stale item version conflicts');
SELECT throws_ok($$SELECT public.unlink_subsidy_purchase(pg_temp.tx('0000000d00', 9), pg_temp.txv(pg_temp.tx('0000000d00', 9)), '[]'::jsonb, NULL)$$,
  '55000', 'subsidy_purchase_conflict', 'missing expected items are a conflict');
SELECT throws_ok($$SELECT public.unlink_subsidy_purchase(pg_temp.tx('0000000d00', 9), 99, pg_temp.exl(pg_temp.tx('0000000d00', 9)), NULL)$$,
  '55000', 'subsidy_purchase_conflict', 'a stale transaction version conflicts');
SELECT is(pg_temp.nlinks(pg_temp.tx('0000000d00', 9)), 1::bigint, 'refused calls left the links in place');

SELECT pg_temp.act('e2170000-0000-4000-8000-000000000004');
SELECT throws_ok($$SELECT pg_temp.unl(pg_temp.tx('0000000d00', 22))$$,
  '42501', 'subsidy_purchase_permission_denied', 'another member cannot unlink A''s pending expense');
SELECT lives_ok($$SELECT pg_temp.unl(pg_temp.tx('0000000d00', 5))$$,
  'applicant B unlinks their own pending expense linked to their own item');
SELECT pg_temp.act('e2170000-0000-4000-8000-000000000005');
SELECT throws_ok($$SELECT pg_temp.unl(pg_temp.tx('0000000d00', 17))$$,
  '42501', 'subsidy_purchase_permission_denied', 'Tier 7 is denied despite the 会計 role');
RESET ROLE;
SELECT is(pg_temp.nlinks(pg_temp.tx('0000000d00', 17)), 1::bigint, 'Tier 7: the link is untouched');

-- ---------------------------------------------------------------------------
-- E. 会計 / admin: approved expense (approval kept), reason rules, other states
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE i215u_tx12_before ON COMMIT DROP AS
SELECT t.version, t.approved_by, t.approved_at, t.approval_status, t.amount, t.financial_account_id, t.receipt_url
FROM public.transactions AS t WHERE t.id = pg_temp.tx('0000000d00', 12);
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('e2170000-0000-4000-8000-000000000002');
CREATE TEMP TABLE i215u_before12 ON COMMIT DROP AS
SELECT pg_temp.usage() AS usage, pg_temp.wallet() AS wallet;
GRANT SELECT ON i215u_before12 TO authenticated;
SELECT throws_ok($$SELECT pg_temp.unl(pg_temp.tx('0000000d00', 13))$$,
  '22023', 'subsidy_reason_required', '会計: an approved expense needs a reason');
SELECT throws_ok($$SELECT pg_temp.unl(pg_temp.tx('0000000d00', 13), '   ')$$,
  '22023', 'subsidy_reason_required', '会計: a blank reason does not count');
SELECT throws_ok($$SELECT pg_temp.unl(pg_temp.tx('0000000d00', 14), '訂正')$$,
  '42501', 'subsidy_transition_consult_required', '会計: a refunded expense is refused (use the admin correction)');
SELECT throws_ok($$SELECT pg_temp.unl(pg_temp.tx('0000000d00', 15), '訂正')$$,
  '22023', 'subsidy_purchase_state_invalid', '会計: a rejected expense is refused');
SELECT is((pg_temp.unl(pg_temp.tx('0000000d00', 12), '  申請を取り下げたため  ') ->> 'approval_status'), 'approved',
  '会計: the approved expense stays approved');
RESET ROLE;
SELECT is(pg_temp.nlinks(pg_temp.tx('0000000d00', 12)), 0::bigint, '会計: no link of the approved expense remains');
SELECT is(
  (SELECT ROW(t.version, t.approved_by, t.approved_at, t.approval_status, t.amount, t.financial_account_id, t.receipt_url)::text
   FROM public.transactions AS t WHERE t.id = pg_temp.tx('0000000d00', 12)),
  (SELECT ROW(b.version + 1, b.approved_by, b.approved_at, b.approval_status, b.amount, b.financial_account_id, b.receipt_url)::text
   FROM i215u_tx12_before AS b),
  '会計: one version bump; approver, approval time, status, amount, wallet and receipt are kept');
SELECT is(pg_temp.audit_rows(pg_temp.tx('0000000d00', 12)), 1::bigint, '会計: exactly one audit row');
SELECT is(
  (SELECT ROW(r ->> 'actor_scope', r ->> 'approval_preserved', r ->> 'reason')::text FROM pg_temp.audit_rpc(pg_temp.tx('0000000d00', 12)) AS r),
  ROW('manager', 'true', '申請を取り下げたため')::text, '会計: audit records approval_preserved, the trimmed reason and the manager scope');
SELECT is(
  (SELECT jsonb_array_length(r -> 'removed_allocations') FROM pg_temp.audit_rpc(pg_temp.tx('0000000d00', 12)) AS r),
  2, '会計: the audit row lists the removed breakdown');
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('e2170000-0000-4000-8000-000000000002');
SELECT is(pg_temp.usage(), (SELECT b.usage FROM i215u_before12 AS b), '会計 unlink of an approved expense: get_budget_usage is unchanged');
SELECT is(pg_temp.wallet(), (SELECT b.wallet FROM i215u_before12 AS b), '会計 unlink of an approved expense: get_wallet_balances is unchanged');
-- A reason on a pending expense is optional but recorded.
SELECT is((pg_temp.unl(pg_temp.tx('0000000d00', 20), '誤って紐付けた') ->> 'approval_status'), 'pending',
  '会計: a pending expense unlinks with an optional reason');
RESET ROLE;
SELECT is(
  (SELECT ROW(r ->> 'actor_scope', r ->> 'approval_preserved', r ->> 'reason')::text FROM pg_temp.audit_rpc(pg_temp.tx('0000000d00', 20)) AS r),
  ROW('manager', 'false', '誤って紐付けた')::text, '会計 pending: the optional reason is recorded, nothing was preserved');

-- A legacy accepted purchase with a recorded approver is confirmed, as in the
-- sibling RPCs: reason required, approval and status preserved.
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('e2170000-0000-4000-8000-000000000001');
SELECT throws_ok($$SELECT pg_temp.unl(pg_temp.tx('0000000d00', 25), '訂正')$$,
  '42501', 'subsidy_purchase_permission_denied', 'applicant: an accepted expense is refused');
SELECT pg_temp.act('e2170000-0000-4000-8000-000000000002');
SELECT throws_ok($$SELECT pg_temp.unl(pg_temp.tx('0000000d00', 23))$$,
  '22023', 'subsidy_reason_required', '会計: an accepted expense with an approver needs a reason');
SELECT throws_ok($$SELECT pg_temp.unl(pg_temp.tx('0000000d00', 24), '訂正')$$,
  '22023', 'subsidy_purchase_state_invalid', '会計: an accepted expense without an approver is not confirmed and is refused');
SELECT is((pg_temp.unl(pg_temp.tx('0000000d00', 23), '旧状態の訂正') ->> 'approval_status'), 'accepted',
  '会計: the accepted expense unlinks and keeps its status');
SELECT is((pg_temp.unl(pg_temp.tx('0000000d00', 26), '自分の申請の訂正') ->> 'approval_status'), 'accepted',
  '会計: unlinking an accepted expense they created themselves works');
RESET ROLE;
SELECT is(pg_temp.nlinks(pg_temp.tx('0000000d00', 23)), 0::bigint, 'accepted: no link remains');
SELECT is(
  (SELECT t.approved_by IS NOT NULL AND t.approved_at IS NOT NULL AND t.approval_status::text = 'accepted'
   FROM public.transactions AS t WHERE t.id = pg_temp.tx('0000000d00', 23)),
  true, 'accepted: approver, approval time and status are kept');
SELECT is(
  (SELECT ROW(r ->> 'actor_scope', r ->> 'approval_preserved', r ->> 'reason', r ->> 'self_involved')::text
   FROM pg_temp.audit_rpc(pg_temp.tx('0000000d00', 23)) AS r),
  ROW('manager', 'true', '旧状態の訂正', 'false')::text, 'accepted: audit records approval_preserved, the reason and not self-involved');
SELECT is((SELECT r ->> 'self_involved' FROM pg_temp.audit_rpc(pg_temp.tx('0000000d00', 26)) AS r), 'true',
  'audit: unlinking an expense the actor created is flagged self_involved');
SELECT is(pg_temp.nlinks(pg_temp.tx('0000000d00', 24)), 1::bigint, 'accepted without approver: the link is untouched');

-- The flag is not required: removal keeps working with the flag off.
UPDATE public.system_config SET value = 'false' WHERE key = 'subsidy_linked_ledger_enabled';
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('e2170000-0000-4000-8000-000000000001');
SELECT lives_ok($$SELECT pg_temp.unl(pg_temp.tx('0000000d00', 16))$$, 'the applicant can unlink with the linked-ledger flag off');
RESET ROLE;
UPDATE public.system_config SET value = 'true' WHERE key = 'subsidy_linked_ledger_enabled';

-- Past-year handling: admin only.
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('e2170000-0000-4000-8000-000000000002');
SELECT throws_ok($$SELECT pg_temp.unl(pg_temp.tx('0000000d00', 18))$$,
  '42501', 'subsidy_past_year_denied', '会計 cannot unlink a past-year expense');
SELECT pg_temp.act('e2170000-0000-4000-8000-000000000003');
SELECT lives_ok($$SELECT pg_temp.unl(pg_temp.tx('0000000d00', 18))$$, 'admin unlinks a past-year expense linked to a past-year item');
RESET ROLE;
SELECT is(pg_temp.nlinks(pg_temp.tx('0000000d00', 18)), 0::bigint, 'admin: the past-year expense has no link left');

-- ---------------------------------------------------------------------------
-- F. After the unlink the expense is an ordinary expense again
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('e2170000-0000-4000-8000-000000000001');
SELECT lives_ok($$SELECT pg_temp.unl(pg_temp.tx('0000000d00', 19))$$, 'applicant unlinks the expense for the plain-edit check');
-- A plain Data API edit would raise subsidy_purchase_rpc_required while linked.
UPDATE public.transactions SET description = 'I215U plain edit' WHERE id = pg_temp.tx('0000000d00', 19);
RESET ROLE;
SELECT is((SELECT description FROM public.transactions WHERE id = pg_temp.tx('0000000d00', 19)), 'I215U plain edit',
  'the owner''s plain Data API edit now succeeds');
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('e2170000-0000-4000-8000-000000000002');
UPDATE public.transactions
SET approval_status = 'approved', approved_by = 'e2170000-0000-4000-8000-000000000002', approved_at = now()
WHERE id = pg_temp.tx('0000000d00', 19);
RESET ROLE;
SELECT is((SELECT approval_status::text FROM public.transactions WHERE id = pg_temp.tx('0000000d00', 19)), 'approved',
  '会計 approves the unlinked expense through the ordinary Data API path');
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('e2170000-0000-4000-8000-000000000001');
SELECT is((SELECT count(*) FROM public.subsidy_item_links AS l WHERE l.transaction_id = pg_temp.tx('0000000d00', 19)), 0::bigint,
  'the unlinked expense shows no subsidy link to its owner');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
