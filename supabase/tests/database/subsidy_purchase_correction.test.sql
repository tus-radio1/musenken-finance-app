-- pgTAP: Issue #90 PR6a. correct_linked_purchase_allocation: admin-only,
-- audited correction of a refunded linked purchase (unlink all, remove some,
-- re-allocate), with dry-run and self-correction flagged (Q2 = B).
-- Spec: .claude/docs/plans/subsidy-pr6-spec.md sections 5 and 9.1.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT no_plan();

CREATE FUNCTION pg_temp.act(p_user uuid, p_extra jsonb DEFAULT '{}'::jsonb)
RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims',
    (jsonb_build_object('sub', p_user, 'role', 'authenticated') || p_extra)::text, true);
$$;
CREATE FUNCTION pg_temp.txv(p_id uuid)
RETURNS integer LANGUAGE sql SECURITY DEFINER AS $$
  SELECT t.version FROM public.transactions AS t WHERE t.id = p_id;
$$;
CREATE FUNCTION pg_temp.itemv(p_id uuid)
RETURNS integer LANGUAGE sql SECURITY DEFINER AS $$
  SELECT si.version FROM public.subsidy_items AS si WHERE si.id = p_id;
$$;
CREATE FUNCTION pg_temp.exp(VARIADIC p_ids uuid[])
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object('id', si.id, 'status', si.status, 'version', si.version)
    ORDER BY si.id), '[]'::jsonb)
  FROM public.subsidy_items AS si WHERE si.id = ANY (p_ids);
$$;
CREATE FUNCTION pg_temp.alloc(p_item uuid, p_amount integer)
RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('subsidy_item_id', p_item, 'allocated_amount', p_amount);
$$;
CREATE FUNCTION pg_temp.links(p_tx uuid)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object('item', l.subsidy_item_id, 'amount', l.allocated_amount)
    ORDER BY l.subsidy_item_id), '[]'::jsonb)
  FROM public.subsidy_item_links AS l WHERE l.transaction_id = p_tx;
$$;
CREATE FUNCTION pg_temp.audits(p_tx uuid)
RETURNS bigint LANGUAGE sql SECURITY DEFINER AS $$
  SELECT count(*) FROM public.audit_logs AS a
  WHERE a.record_id = p_tx::text AND a.source = 'db_rpc'
    AND a.new_data -> '_rpc' ->> 'name' = 'correct_linked_purchase_allocation';
$$;
-- Shorthand: correction of p_tx with its current version and the given expectation.
CREATE FUNCTION pg_temp.fix(p_tx uuid, p_allocs jsonb, p_expected jsonb, p_dry boolean,
  p_reason text DEFAULT '返金済み購入の紐付けを訂正')
RETURNS jsonb LANGUAGE sql AS $$
  SELECT public.correct_linked_purchase_allocation(p_tx, pg_temp.txv(p_tx), p_allocs, p_expected, p_reason, p_dry);
$$;
GRANT EXECUTE ON FUNCTION pg_temp.txv(uuid), pg_temp.itemv(uuid), pg_temp.exp(uuid[]),
  pg_temp.links(uuid), pg_temp.audits(uuid) TO authenticated;

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------
-- Users: 01 applicant A, 02 会計, 03 admin X (actor), 04 admin Y,
-- 05 Tier 7 + admin, 06 password-pending admin, 07 member B.
INSERT INTO auth.users (id, email)
SELECT ('c6000000-0000-4000-8000-0000000002' || lpad(n::text, 2, '0'))::uuid,
       'pr6-fix-' || n || '@example.test'
FROM generate_series(1, 7) AS n;
INSERT INTO public.profiles (id, name, student_number, grade)
SELECT u.id, 'PR6 fix ' || right(u.id::text, 2), '99612' || right(u.id::text, 2), 2
FROM auth.users AS u WHERE u.id::text LIKE 'c6000000-0000-4000-8000-0000000002%'
ON CONFLICT (id) DO NOTHING;
INSERT INTO public.accounting_groups (id, name, type) VALUES
  ('c6320000-0000-4000-8000-000000000001', 'PR6 fix group G', 'general'),
  ('c6320000-0000-4000-8000-000000000002', 'PR6 fix group G2', 'general');
INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('c6120000-0000-4000-8000-000000000001', 'PR6 fix member', 'general', 'c6320000-0000-4000-8000-000000000001'),
  ('c6120000-0000-4000-8000-000000000002', '会計', 'accounting', NULL),
  ('c6120000-0000-4000-8000-000000000003', 'PR6 fix admin', 'admin', NULL),
  ('c6120000-0000-4000-8000-000000000004', '仮部員', 'general', NULL);
INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('c6000000-0000-4000-8000-000000000201', 'c6120000-0000-4000-8000-000000000001'),
  ('c6000000-0000-4000-8000-000000000202', 'c6120000-0000-4000-8000-000000000002'),
  ('c6000000-0000-4000-8000-000000000203', 'c6120000-0000-4000-8000-000000000003'),
  ('c6000000-0000-4000-8000-000000000204', 'c6120000-0000-4000-8000-000000000003'),
  ('c6000000-0000-4000-8000-000000000205', 'c6120000-0000-4000-8000-000000000003'),
  ('c6000000-0000-4000-8000-000000000205', 'c6120000-0000-4000-8000-000000000004'),
  ('c6000000-0000-4000-8000-000000000206', 'c6120000-0000-4000-8000-000000000003'),
  ('c6000000-0000-4000-8000-000000000207', 'c6120000-0000-4000-8000-000000000001');

UPDATE public.fiscal_years SET is_current = false WHERE is_current;
INSERT INTO public.fiscal_years (year, start_date, end_date, is_current) VALUES
  (2089, DATE '2089-04-01', DATE '2090-03-31', false),
  (2090, DATE '2090-04-01', DATE '2091-03-31', true);
INSERT INTO public.financial_accounts (id, name, type, is_active, display_order) VALUES
  ('c6720000-0000-4000-8000-000000000001', 'PR6 fix cash', 'cash', true, -2200);

-- Items K01-K10 (linked, requested 10000, approved 8000).
INSERT INTO public.subsidy_items (
  id, category, term, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, approved_amount, justification, status, ledger_mode, filing_locked
)
SELECT ('c6520000-0000-4000-8000-0000000000' || lpad(v.n::text, 2, '0'))::uuid,
  'activity', 1, 'equipment', v.grp::uuid, v.applicant::uuid, v.fy, 'PR6 fix item ' || v.n,
  10000, 8000, 'r', v.status::public.subsidy_status, 'linked', v.locked
FROM (VALUES
  (1, 'c6320000-0000-4000-8000-000000000001', 'c6000000-0000-4000-8000-000000000201', 2090, 'approved', false),
  (2, 'c6320000-0000-4000-8000-000000000001', 'c6000000-0000-4000-8000-000000000201', 2090, 'approved', false),
  (3, 'c6320000-0000-4000-8000-000000000001', 'c6000000-0000-4000-8000-000000000201', 2090, 'unexecuted', false),
  (4, 'c6320000-0000-4000-8000-000000000001', 'c6000000-0000-4000-8000-000000000201', 2090, 'approved', true),
  (5, 'c6320000-0000-4000-8000-000000000001', 'c6000000-0000-4000-8000-000000000201', 2090, 'receipt_received', false),
  (6, 'c6320000-0000-4000-8000-000000000001', 'c6000000-0000-4000-8000-000000000201', 2090, 'approved', false),
  (7, 'c6320000-0000-4000-8000-000000000002', 'c6000000-0000-4000-8000-000000000201', 2090, 'approved', false),
  (8, 'c6320000-0000-4000-8000-000000000001', 'c6000000-0000-4000-8000-000000000201', 2090, 'pending', false),
  (9, 'c6320000-0000-4000-8000-000000000001', 'c6000000-0000-4000-8000-000000000203', 2090, 'approved', false),
  (10, 'c6320000-0000-4000-8000-000000000001', 'c6000000-0000-4000-8000-000000000201', 2089, 'unexecuted', false)
) AS v(n, grp, applicant, fy, status, locked);

-- Purchases: refunded unless noted; created by A unless noted.
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, transaction_kind, approval_status, created_by,
  approved_by, approved_at, receipt_url
)
SELECT ('c6620000-0000-4000-8000-0000000000' || v.n)::uuid,
  v.d::date, v.amount, 'PR6 fix tx ' || v.n, 'c6320000-0000-4000-8000-000000000001', v.fy,
  'c6720000-0000-4000-8000-000000000001', v.kind, v.status::public.approval_status, v.creator::uuid,
  'c6000000-0000-4000-8000-000000000202', now(),
  CASE WHEN v.kind = 'expense' THEN 'c6000000-0000-4000-8000-000000000201/fix' || v.n || '.jpg' END
FROM (VALUES
  ('01', '2090-05-01', -12000, 'expense', 'refunded', 'c6000000-0000-4000-8000-000000000201', 2090),
  ('02', '2090-05-02', -5000, 'expense', 'refunded', 'c6000000-0000-4000-8000-000000000201', 2090),
  ('03', '2090-05-03', -5000, 'expense', 'approved', 'c6000000-0000-4000-8000-000000000201', 2090),
  ('04', '2090-05-04', -5000, 'expense', 'refunded', 'c6000000-0000-4000-8000-000000000201', 2090),
  ('05', '2090-05-05', -5000, 'expense', 'refunded', 'c6000000-0000-4000-8000-000000000201', 2090),
  ('06', '2090-05-06', -5000, 'expense', 'refunded', 'c6000000-0000-4000-8000-000000000201', 2090),
  ('07', '2090-05-07', -5000, 'expense', 'refunded', 'c6000000-0000-4000-8000-000000000203', 2090),
  ('08', '2090-05-08', -3000, 'expense', 'refunded', 'c6000000-0000-4000-8000-000000000201', 2090),
  ('09', '2090-05-09', -5000, 'expense', 'refunded', 'c6000000-0000-4000-8000-000000000201', 2090),
  ('10', '2089-05-10', -4000, 'expense', 'refunded', 'c6000000-0000-4000-8000-000000000201', 2089),
  ('61', '2090-05-11', 5000, 'income', 'pending', 'c6000000-0000-4000-8000-000000000202', 2090)
) AS v(n, d, amount, kind, status, creator, fy);

INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
SELECT ('c6520000-0000-4000-8000-0000000000' || v.item)::uuid,
  ('c6620000-0000-4000-8000-0000000000' || v.tx)::uuid, v.role, v.amount,
  'c6000000-0000-4000-8000-000000000202'
FROM (VALUES
  ('01', '01', 'purchase', 8000), ('02', '01', 'purchase', 4000),
  ('03', '02', 'purchase', 5000),
  ('01', '03', 'purchase', 5000),
  ('04', '04', 'purchase', 5000),
  ('05', '05', 'purchase', 5000),
  ('06', '06', 'purchase', 5000), ('06', '61', 'grant', 5000),
  ('02', '07', 'purchase', 5000),
  ('09', '08', 'purchase', 3000),
  ('10', '10', 'purchase', 4000)
) AS v(item, tx, role, amount);
SET CONSTRAINTS ALL IMMEDIATE;

-- ---------------------------------------------------------------------------
-- A. Catalog
-- ---------------------------------------------------------------------------
SELECT ok(
  (SELECT p.prosecdef AND p.proconfig @> ARRAY['search_path=""']
     AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
     AND p.prorettype = 'jsonb'::regtype AND p.pronargdefaults = 0
   FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'public.correct_linked_purchase_allocation(uuid,integer,jsonb,jsonb,text,boolean)'::regprocedure),
  'correction RPC: definer, empty search path, postgres owner, jsonb, no defaults'
);
SELECT is(
  (SELECT count(*) FROM pg_catalog.pg_proc AS p JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'correct_linked_purchase_allocation'),
  1::bigint, 'no overloads of the correction RPC');
SELECT ok(
  has_function_privilege('authenticated', 'public.correct_linked_purchase_allocation(uuid,integer,jsonb,jsonb,text,boolean)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.correct_linked_purchase_allocation(uuid,integer,jsonb,jsonb,text,boolean)', 'EXECUTE')
  AND NOT has_function_privilege('service_role', 'public.correct_linked_purchase_allocation(uuid,integer,jsonb,jsonb,text,boolean)', 'EXECUTE')
  AND NOT EXISTS (
    SELECT 1 FROM pg_catalog.aclexplode((SELECT p.proacl FROM pg_catalog.pg_proc AS p
      WHERE p.oid = 'public.correct_linked_purchase_allocation(uuid,integer,jsonb,jsonb,text,boolean)'::regprocedure)) AS acl
    WHERE acl.grantee = 0),
  'only authenticated can execute the correction RPC');

-- ---------------------------------------------------------------------------
-- B. Authorization: admin only (self-correction allowed and flagged)
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000202');
SELECT throws_ok(
  $$SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000001', '[]'::jsonb,
      pg_temp.exp('c6520000-0000-4000-8000-000000000001', 'c6520000-0000-4000-8000-000000000002'), true)$$,
  '42501', 'subsidy_purchase_permission_denied', '会計 alone cannot correct');
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000201');
SELECT throws_ok(
  $$SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000001', '[]'::jsonb, '[]'::jsonb, true)$$,
  '42501', 'subsidy_purchase_permission_denied', 'the purchase creator (member) cannot correct');
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000207');
SELECT throws_ok(
  $$SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000001', '[]'::jsonb, '[]'::jsonb, true)$$,
  '42501', 'subsidy_purchase_permission_denied', 'a group member cannot correct');
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000205');
SELECT throws_ok(
  $$SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000001', '[]'::jsonb, '[]'::jsonb, true)$$,
  '42501', 'subsidy_purchase_permission_denied', 'Tier 7 is refused even with the admin role');
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000206', '{"app_metadata":{"must_change_password":true}}');
SELECT throws_ok(
  $$SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000001', '[]'::jsonb, '[]'::jsonb, true)$$,
  '42501', 'subsidy_password_change_required', 'a password-pending admin is refused');
SELECT set_config('request.jwt.claims', '{"role":"authenticated"}', true);
SELECT throws_ok(
  $$SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000001', '[]'::jsonb, '[]'::jsonb, true)$$,
  '42501', 'subsidy_auth_required', 'a null UID is refused');
RESET ROLE;
SET LOCAL ROLE anon;
SELECT throws_ok(
  $$SELECT public.correct_linked_purchase_allocation('c6620000-0000-4000-8000-000000000001', 1, '[]', '[]', 'x', true)$$,
  '42501', 'permission denied for function correct_linked_purchase_allocation', 'anon cannot execute');
RESET ROLE;
SET LOCAL ROLE service_role;
SELECT throws_ok(
  $$SELECT public.correct_linked_purchase_allocation('c6620000-0000-4000-8000-000000000001', 1, '[]', '[]', 'x', true)$$,
  '42501', 'permission denied for function correct_linked_purchase_allocation', 'service_role cannot execute');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- C. Input validation and preconditions (admin X)
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000203');
SELECT throws_ok(
  $$SELECT public.correct_linked_purchase_allocation('c6620000-0000-4000-8000-000000000001', 1, '[]',
      pg_temp.exp('c6520000-0000-4000-8000-000000000001', 'c6520000-0000-4000-8000-000000000002'), 'x', NULL)$$,
  '22023', 'subsidy_invalid_input', 'a null dry-run flag is invalid');
SELECT throws_ok(
  $$SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000001', '[]'::jsonb,
      pg_temp.exp('c6520000-0000-4000-8000-000000000001', 'c6520000-0000-4000-8000-000000000002'), true, NULL)$$,
  '22023', 'subsidy_reason_required', 'a reason is required');
SELECT throws_ok(
  $$SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000001', '[]'::jsonb,
      pg_temp.exp('c6520000-0000-4000-8000-000000000001', 'c6520000-0000-4000-8000-000000000002'), true, '   ')$$,
  '22023', 'subsidy_reason_required', 'a blank reason is refused');
SELECT throws_ok(
  $$SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000001', '{}'::jsonb, '[]'::jsonb, true)$$,
  '22023', 'subsidy_invalid_input', 'allocations must be an array');
SELECT throws_ok(
  $$SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000001',
      '[{"subsidy_item_id":"c6520000-0000-4000-8000-000000000001","allocated_amount":0}]'::jsonb, '[]'::jsonb, true)$$,
  '22023', 'subsidy_invalid_input', 'a non-empty allocation set goes through the PR5 parser');
SELECT throws_ok(
  $$SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000009', '[]'::jsonb, '[]'::jsonb, true)$$,
  'P0002', 'subsidy_purchase_not_found', 'a purchase without links is not found');
SELECT throws_ok(
  $$SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000061', '[]'::jsonb, '[]'::jsonb, true)$$,
  'P0002', 'subsidy_purchase_not_found', 'a grant transaction is not found');
SELECT throws_ok(
  $$SELECT public.correct_linked_purchase_allocation(gen_random_uuid(), 1, '[]'::jsonb, '[]'::jsonb, 'x', true)$$,
  'P0002', 'subsidy_purchase_not_found', 'an unknown transaction is not found');
SELECT throws_ok(
  $$SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000003', '[]'::jsonb,
      pg_temp.exp('c6520000-0000-4000-8000-000000000001'), true)$$,
  '22023', 'subsidy_purchase_state_invalid', 'only refunded purchases are corrected here');
SELECT throws_ok(
  $$SELECT public.correct_linked_purchase_allocation('c6620000-0000-4000-8000-000000000001', 7, '[]'::jsonb,
      pg_temp.exp('c6520000-0000-4000-8000-000000000001', 'c6520000-0000-4000-8000-000000000002'), 'x', true)$$,
  '55000', 'subsidy_purchase_conflict', 'a stale transaction version conflicts');
SELECT throws_ok(
  $$SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000001', '[]'::jsonb,
      pg_temp.exp('c6520000-0000-4000-8000-000000000001'), true)$$,
  '55000', 'subsidy_purchase_conflict', 'item expectations must cover exactly the union');
SELECT throws_ok(
  $$SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000001', '[]'::jsonb,
      jsonb_build_array(
        jsonb_build_object('id', 'c6520000-0000-4000-8000-000000000001', 'status', 'approved', 'version', 9),
        jsonb_build_object('id', 'c6520000-0000-4000-8000-000000000002', 'status', 'approved', 'version', 1)), true)$$,
  '55000', 'subsidy_status_conflict', 'a stale item version conflicts');
SELECT throws_ok(
  $$SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000004', '[]'::jsonb,
      pg_temp.exp('c6520000-0000-4000-8000-000000000004'), true)$$,
  '42501', 'subsidy_purchase_locked', 'a filing-locked item refuses the correction');
SELECT throws_ok(
  $$SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000006', '[]'::jsonb,
      pg_temp.exp('c6520000-0000-4000-8000-000000000006'), true)$$,
  '42501', 'subsidy_purchase_locked', 'a live grant link on an affected item refuses the correction (D6)');
SELECT throws_ok(
  $$SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000005', '[]'::jsonb,
      pg_temp.exp('c6520000-0000-4000-8000-000000000005'), true)$$,
  '42501', 'subsidy_transition_consult_required', 'a 領収書受領済 item must move back to approved first');
SELECT throws_ok(
  $$SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000001',
      jsonb_build_array(pg_temp.alloc('c6520000-0000-4000-8000-000000000001', 8000),
                        pg_temp.alloc('c6520000-0000-4000-8000-000000000002', 4000),
                        pg_temp.alloc('c6520000-0000-4000-8000-000000000003', 1)),
      pg_temp.exp('c6520000-0000-4000-8000-000000000001', 'c6520000-0000-4000-8000-000000000002',
                  'c6520000-0000-4000-8000-000000000003'), true)$$,
  '22023', 'subsidy_purchase_state_invalid', 'an added pair needs an approved item');
SELECT throws_ok(
  $$SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000001',
      jsonb_build_array(pg_temp.alloc('c6520000-0000-4000-8000-000000000001', 8000),
                        pg_temp.alloc('c6520000-0000-4000-8000-000000000007', 4000)),
      pg_temp.exp('c6520000-0000-4000-8000-000000000001', 'c6520000-0000-4000-8000-000000000002',
                  'c6520000-0000-4000-8000-000000000007'), true)$$,
  '22023', 'subsidy_invalid_input', 'an added pair needs the purchase group');
SELECT throws_ok(
  $$SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000001',
      jsonb_build_array(pg_temp.alloc('c6520000-0000-4000-8000-000000000001', 8000),
                        pg_temp.alloc('c6520000-0000-4000-8000-000000000009', 1000)),
      pg_temp.exp('c6520000-0000-4000-8000-000000000001', 'c6520000-0000-4000-8000-000000000002',
                  'c6520000-0000-4000-8000-000000000009'), true)$$,
  '42501', 'subsidy_linked_feature_disabled', 'a new pair needs the linked-ledger flag');
SELECT throws_ok(
  $$SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000001',
      jsonb_build_array(pg_temp.alloc('c6520000-0000-4000-8000-000000000001', 9000),
                        pg_temp.alloc('c6520000-0000-4000-8000-000000000002', 4000)),
      pg_temp.exp('c6520000-0000-4000-8000-000000000001', 'c6520000-0000-4000-8000-000000000002'), true)$$,
  '22023', 'subsidy_purchase_allocation_exceeded', 'the allocation total cannot exceed the receipt');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- D. Dry-run (no writes) and noop
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE pr6_fix_before ON COMMIT DROP AS
SELECT pg_temp.links('c6620000-0000-4000-8000-000000000001') AS links,
  pg_temp.txv('c6620000-0000-4000-8000-000000000001') AS txv,
  pg_temp.exp('c6520000-0000-4000-8000-000000000001', 'c6520000-0000-4000-8000-000000000002') AS items,
  (SELECT count(*) FROM public.audit_logs) AS audits;
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000203');
CREATE TEMP TABLE pr6_fix_dry ON COMMIT DROP AS
SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000001',
  jsonb_build_array(pg_temp.alloc('c6520000-0000-4000-8000-000000000001', 8000)),
  pg_temp.exp('c6520000-0000-4000-8000-000000000001', 'c6520000-0000-4000-8000-000000000002'), true) AS r;
RESET ROLE;
SELECT is(
  (SELECT r - 'preview' - 'items' FROM pr6_fix_dry),
  jsonb_build_object('schema_version', 1, 'operation', 'correct_linked_purchase_allocation',
    'transaction_id', 'c6620000-0000-4000-8000-000000000001', 'transaction_version', 2,
    'approval_status', 'refunded', 'noop', false, 'replayed', false,
    'old_receipt_url', 'c6000000-0000-4000-8000-000000000201/fix01.jpg',
    'new_receipt_url', 'c6000000-0000-4000-8000-000000000201/fix01.jpg',
    'dry_run', true, 'applied', false, 'self_involved', false),
  'dry-run result: PR5 shape, projected version, not applied, not self-involved');
SELECT is(
  (SELECT (r -> 'preview') - 'allocations_before' - 'allocations_after' FROM pr6_fix_dry),
  '{"unallocated_before":0,"unallocated_after":4000,"items":[{"id":"c6520000-0000-4000-8000-000000000001","status":"approved","confirmed_total_before":13000,"confirmed_total_after":13000,"warnings":[]},{"id":"c6520000-0000-4000-8000-000000000002","status":"approved","confirmed_total_before":9000,"confirmed_total_after":5000,"warnings":[]}]}'::jsonb,
  'dry-run preview: unallocated remainder and per-item confirmed totals (other purchases included)');
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000203');
SELECT is(
  (pg_temp.fix('c6620000-0000-4000-8000-000000000001',
     jsonb_build_array(pg_temp.alloc('c6520000-0000-4000-8000-000000000002', 4000)),
     pg_temp.exp('c6520000-0000-4000-8000-000000000001', 'c6520000-0000-4000-8000-000000000002'), true)
   -> 'preview' -> 'items' -> 0),
  '{"id":"c6520000-0000-4000-8000-000000000001","status":"approved","confirmed_total_before":13000,"confirmed_total_after":5000,"warnings":["item_now_below_requested_amount"]}'::jsonb,
  'dry-run warns when an item drops below its requested amount');
RESET ROLE;
SELECT is((SELECT jsonb_array_length(r -> 'preview' -> 'allocations_before') || '/' ||
                  jsonb_array_length(r -> 'preview' -> 'allocations_after') FROM pr6_fix_dry),
  '2/1', 'dry-run preview shows the allocations before and after');
SELECT ok(
  pg_temp.links('c6620000-0000-4000-8000-000000000001') = (SELECT links FROM pr6_fix_before)
  AND pg_temp.txv('c6620000-0000-4000-8000-000000000001') = (SELECT txv FROM pr6_fix_before)
  AND pg_temp.exp('c6520000-0000-4000-8000-000000000001', 'c6520000-0000-4000-8000-000000000002') = (SELECT items FROM pr6_fix_before)
  AND (SELECT count(*) FROM public.audit_logs) = (SELECT audits FROM pr6_fix_before),
  'dry-run writes nothing');

SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000203');
SELECT is(
  (pg_temp.fix('c6620000-0000-4000-8000-000000000001',
     jsonb_build_array(pg_temp.alloc('c6520000-0000-4000-8000-000000000002', 4000),
                       pg_temp.alloc('c6520000-0000-4000-8000-000000000001', 8000)),
     pg_temp.exp('c6520000-0000-4000-8000-000000000001', 'c6520000-0000-4000-8000-000000000002'), false)
   ->> 'noop'),
  'true', 'identical allocations (any order) are a noop');
RESET ROLE;
SELECT ok(
  pg_temp.txv('c6620000-0000-4000-8000-000000000001') = (SELECT txv FROM pr6_fix_before)
  AND (SELECT count(*) FROM public.audit_logs) = (SELECT audits FROM pr6_fix_before),
  'a noop execution writes nothing');

-- ---------------------------------------------------------------------------
-- E. Partial removal (executed)
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE pr6_fix_tx_before ON COMMIT DROP AS
SELECT to_jsonb(t) - 'version' - 'subsidy_purchase_revision' - 'updated_at' AS row_data,
  t.subsidy_purchase_revision AS revision
FROM public.transactions AS t WHERE t.id = 'c6620000-0000-4000-8000-000000000001';
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000203');
CREATE TEMP TABLE pr6_fix_run ON COMMIT DROP AS
SELECT pg_temp.fix('c6620000-0000-4000-8000-000000000001',
  jsonb_build_array(pg_temp.alloc('c6520000-0000-4000-8000-000000000001', 8000)),
  pg_temp.exp('c6520000-0000-4000-8000-000000000001', 'c6520000-0000-4000-8000-000000000002'), false) AS r;
RESET ROLE;
SELECT is((SELECT (r ->> 'applied') || '/' || (r ->> 'dry_run') || '/' || (r ->> 'transaction_version') FROM pr6_fix_run),
  'true/false/2', 'partial removal applied with one transaction version bump');
SELECT is(pg_temp.links('c6620000-0000-4000-8000-000000000001'),
  '[{"item":"c6520000-0000-4000-8000-000000000001","amount":8000}]'::jsonb, 'only the kept pair remains');
SELECT is(
  (SELECT to_jsonb(t) - 'version' - 'subsidy_purchase_revision' - 'updated_at'
   FROM public.transactions AS t WHERE t.id = 'c6620000-0000-4000-8000-000000000001'),
  (SELECT row_data FROM pr6_fix_tx_before),
  'content, amount, receipt, wallet and approval fields are untouched');
SELECT is((SELECT subsidy_purchase_revision FROM public.transactions WHERE id = 'c6620000-0000-4000-8000-000000000001'),
  (SELECT revision + 1 FROM pr6_fix_tx_before), 'the purchase revision moves once');
SELECT is(
  pg_temp.exp('c6520000-0000-4000-8000-000000000001', 'c6520000-0000-4000-8000-000000000002'),
  jsonb_build_array(
    jsonb_build_object('id', 'c6520000-0000-4000-8000-000000000001', 'status', 'approved', 'version', 1),
    jsonb_build_object('id', 'c6520000-0000-4000-8000-000000000002', 'status', 'approved', 'version', 2)),
  'only the changed item gets one version bump');
SELECT is(pg_temp.audits('c6620000-0000-4000-8000-000000000001'), 1::bigint, 'one semantic audit row');
SELECT ok(
  (SELECT a.action = 'UPDATE' AND a.table_name = 'transactions'
      AND a.changed_by = 'c6000000-0000-4000-8000-000000000203'
      AND a.new_data -> '_rpc' ->> 'reason' = '返金済み購入の紐付けを訂正'
      AND a.new_data -> '_rpc' ->> 'correction' = 'true'
      AND a.new_data -> '_rpc' ->> 'self_involved' = 'false'
      AND a.new_data -> '_rpc' -> 'affected_item_ids' = '["c6520000-0000-4000-8000-000000000002"]'::jsonb
      AND jsonb_array_length(a.new_data -> '_rpc' -> 'allocations_before') = 2
      AND jsonb_array_length(a.new_data -> '_rpc' -> 'allocations_after') = 1
      AND a.new_data -> '_rpc' -> 'items_before' -> 1 ->> 'version' = '1'
      AND a.new_data -> '_rpc' -> 'items_after' -> 1 ->> 'version' = '2'
      AND a.new_data -> '_rpc' -> 'confirmed_totals' -> 1 ->> 'confirmed_total_after' = '5000'
      AND a.old_data ->> 'transaction_version' = '1' AND a.new_data ->> 'transaction_version' = '2'
   FROM public.audit_logs AS a
   WHERE a.record_id = 'c6620000-0000-4000-8000-000000000001' AND a.source = 'db_rpc'),
  'audit records reason, correction flag, self flag, allocations, items and totals');

-- Change an existing pair with the flag off (no new pair), then add one with the flag on.
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000203');
SELECT is(
  (pg_temp.fix('c6620000-0000-4000-8000-000000000001',
     jsonb_build_array(pg_temp.alloc('c6520000-0000-4000-8000-000000000001', 6000)),
     pg_temp.exp('c6520000-0000-4000-8000-000000000001'), false) ->> 'applied'),
  'true', 'changing an existing pair needs no flag');
RESET ROLE;
UPDATE public.system_config SET value = 'true' WHERE key = 'subsidy_linked_ledger_enabled';
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000203');
SELECT is(
  (pg_temp.fix('c6620000-0000-4000-8000-000000000001',
     jsonb_build_array(pg_temp.alloc('c6520000-0000-4000-8000-000000000001', 6000),
                       pg_temp.alloc('c6520000-0000-4000-8000-000000000002', 6000)),
     pg_temp.exp('c6520000-0000-4000-8000-000000000001', 'c6520000-0000-4000-8000-000000000002'), false)
   ->> 'transaction_version'),
  '4', 're-allocation to a new approved item works with the flag on');
RESET ROLE;
UPDATE public.system_config SET value = 'false' WHERE key = 'subsidy_linked_ledger_enabled';
SELECT is(pg_temp.links('c6620000-0000-4000-8000-000000000001'),
  '[{"item":"c6520000-0000-4000-8000-000000000001","amount":6000},{"item":"c6520000-0000-4000-8000-000000000002","amount":6000}]'::jsonb,
  're-allocated pairs persisted');
SELECT is((SELECT value FROM public.system_config WHERE key = 'subsidy_linked_ledger_enabled'), 'false',
  'the flag is restored to false');

-- ---------------------------------------------------------------------------
-- F. Unlink all, self-correction, past fiscal year
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000203');
SELECT is(
  (pg_temp.fix('c6620000-0000-4000-8000-000000000002', '[]'::jsonb,
     pg_temp.exp('c6520000-0000-4000-8000-000000000003'), false) -> 'preview' -> 'items' -> 0 -> 'warnings'),
  '["item_without_confirmed_purchase"]'::jsonb, 'unlink-all from an unexecuted item is allowed and warns');
RESET ROLE;
SELECT ok(
  pg_temp.links('c6620000-0000-4000-8000-000000000002') = '[]'::jsonb
  AND (SELECT approval_status = 'refunded' AND amount = -5000 AND deleted_at IS NULL
       FROM public.transactions WHERE id = 'c6620000-0000-4000-8000-000000000002'),
  'unlink-all leaves an ordinary refunded expense');
SELECT is(pg_temp.itemv('c6520000-0000-4000-8000-000000000003'), 2, 'the unlinked item is bumped once');

SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000203');
SELECT is(
  (pg_temp.fix('c6620000-0000-4000-8000-000000000007',
     jsonb_build_array(pg_temp.alloc('c6520000-0000-4000-8000-000000000002', 4000)),
     pg_temp.exp('c6520000-0000-4000-8000-000000000002'), false) ->> 'self_involved'),
  'true', 'an admin may correct a purchase they created (flagged)');
SELECT is(
  (pg_temp.fix('c6620000-0000-4000-8000-000000000008', '[]'::jsonb,
     pg_temp.exp('c6520000-0000-4000-8000-000000000009'), true) ->> 'self_involved'),
  'true', 'the dry-run flags an item the admin applied for');
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000204');
SELECT is(
  (pg_temp.fix('c6620000-0000-4000-8000-000000000008', '[]'::jsonb,
     pg_temp.exp('c6520000-0000-4000-8000-000000000009'), true) ->> 'self_involved'),
  'false', 'another admin is not self-involved');
SELECT is(
  (pg_temp.fix('c6620000-0000-4000-8000-000000000010', '[]'::jsonb,
     pg_temp.exp('c6520000-0000-4000-8000-000000000010'), false) ->> 'applied'),
  'true', 'admin may correct a past-year purchase');
RESET ROLE;
SELECT ok(
  (SELECT a.new_data -> '_rpc' ->> 'self_involved' = 'true' FROM public.audit_logs AS a
   WHERE a.record_id = 'c6620000-0000-4000-8000-000000000007' AND a.source = 'db_rpc'),
  'the audit row marks the self-correction');

-- ---------------------------------------------------------------------------
-- G. Deferred PR4 invariants still bind crafted writes
-- ---------------------------------------------------------------------------
SELECT throws_ok(
  $$UPDATE public.subsidy_item_links SET allocated_amount = 99999
    WHERE transaction_id = 'c6620000-0000-4000-8000-000000000001'
      AND subsidy_item_id = 'c6520000-0000-4000-8000-000000000001'$$,
  '23514', 'subsidy_item_links: allocations do not match the transaction amount',
  'I3 still refuses an over-allocation written outside the RPC');

SELECT * FROM finish();
ROLLBACK;
