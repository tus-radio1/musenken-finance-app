-- pgTAP: Issue #215 PR B1. Purchases linked before 審査通過, applicant
-- link_existing on their own pending expense, requested-amount edits before
-- 審査通過, the group lock on update_own_subsidy_item, and the O6 send-back.
-- Design: .claude/docs/plans/issue-215-pr-b-applicant-link.md (+ addendum).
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
CREATE FUNCTION pg_temp.exp(VARIADIC p_ids uuid[])
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object('id', si.id, 'status', si.status, 'version', si.version)
    ORDER BY si.id), '[]'::jsonb)
  FROM public.subsidy_items AS si WHERE si.id = ANY (p_ids);
$$;
CREATE FUNCTION pg_temp.txv(p_id uuid)
RETURNS integer LANGUAGE sql SECURITY DEFINER AS $$
  SELECT t.version FROM public.transactions AS t WHERE t.id = p_id;
$$;
CREATE FUNCTION pg_temp.itemv(p_id uuid)
RETURNS integer LANGUAGE sql SECURITY DEFINER AS $$
  SELECT si.version FROM public.subsidy_items AS si WHERE si.id = p_id;
$$;
CREATE FUNCTION pg_temp.alloc(p_item uuid, p_amount integer)
RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('subsidy_item_id', p_item, 'allocated_amount', p_amount);
$$;
CREATE FUNCTION pg_temp.purchase(p_date text, p_amount integer, p_group uuid, p_receipt text)
RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('date', p_date, 'amount', p_amount, 'accounting_group_id', p_group,
    'description', '[支援金] テスト', 'receipt_url', p_receipt);
$$;
-- Item / transaction id builders: 'e2155000-...-0000000000NN' and a base id.
CREATE FUNCTION pg_temp.item(p_n integer)
RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('e2155000-0000-4000-8000-0000000000' || lpad(p_n::text, 2, '0'))::uuid;
$$;
CREATE FUNCTION pg_temp.tx(p_prefix text, p_n integer)
RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('e2156000-0000-4000-8000-' || p_prefix || lpad(p_n::text, 2, '0'))::uuid;
$$;
-- Shorthand for a set_subsidy_status call on the current version.
CREATE FUNCTION pg_temp.st(
  p_id uuid, p_to public.subsidy_status, p_reason text, p_dry boolean,
  p_amount integer DEFAULT NULL
)
RETURNS jsonb LANGUAGE sql AS $$
  SELECT public.set_subsidy_status(
    p_id,
    (SELECT si.status FROM public.subsidy_items AS si WHERE si.id = p_id),
    pg_temp.itemv(p_id), p_to, p_reason, p_amount, p_dry, NULL);
$$;

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------
-- Users: 01 applicant A, 02 会計, 03 admin, 04 applicant B, 05 Tier 7 + 会計,
-- 06 password-pending member.
INSERT INTO auth.users (id, email)
SELECT ('e2150000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid,
       'i215-user-' || n || '@example.test'
FROM generate_series(1, 6) AS n;
INSERT INTO public.profiles (id, name, student_number, grade)
SELECT u.id, 'I215 ' || right(u.id::text, 2), '99215' || right(u.id::text, 2), 2
FROM auth.users AS u
WHERE u.id::text LIKE 'e2150000-0000-4000-8000-%'
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.accounting_groups (id, name, type) VALUES
  ('e2153000-0000-4000-8000-000000000001', 'I215 group G', 'general'),
  ('e2153000-0000-4000-8000-000000000002', 'I215 group G2', 'general');
INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('e2151000-0000-4000-8000-000000000001', 'I215 member', 'general', NULL),
  ('e2151000-0000-4000-8000-000000000002', '会計', 'accounting', NULL),
  ('e2151000-0000-4000-8000-000000000003', 'I215 admin', 'admin', NULL),
  ('e2151000-0000-4000-8000-000000000004', '仮部員', 'general', NULL);
INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('e2150000-0000-4000-8000-000000000001', 'e2151000-0000-4000-8000-000000000001'),
  ('e2150000-0000-4000-8000-000000000002', 'e2151000-0000-4000-8000-000000000002'),
  ('e2150000-0000-4000-8000-000000000003', 'e2151000-0000-4000-8000-000000000003'),
  ('e2150000-0000-4000-8000-000000000004', 'e2151000-0000-4000-8000-000000000001'),
  ('e2150000-0000-4000-8000-000000000005', 'e2151000-0000-4000-8000-000000000002'),
  ('e2150000-0000-4000-8000-000000000005', 'e2151000-0000-4000-8000-000000000004'),
  ('e2150000-0000-4000-8000-000000000006', 'e2151000-0000-4000-8000-000000000001');

UPDATE public.fiscal_years SET is_current = false WHERE is_current;
INSERT INTO public.fiscal_years (year, start_date, end_date, is_current) VALUES
  (2096, DATE '2096-04-01', DATE '2097-03-31', false),
  (2097, DATE '2097-04-01', DATE '2098-03-31', true);
INSERT INTO public.financial_accounts (id, name, type, is_active, display_order) VALUES
  ('e2157000-0000-4000-8000-000000000001', 'I215 cash', 'cash', true, -1000);

-- Items. Group G, FY 2097, applicant A, linked, requested 10000, approved 8000
-- unless noted. 1-12 are the status matrix; the rest are single-purpose.
--  1 受付中  2 受付済  3 申請中  4 審査通過  5 領収書受領済  6 提出済 (locked)
--  7 受領済  8 却下  9 申請拒否  10 未執行  11 legacy_virtual  12 審査通過 + filing lock
--  13 base item for update_linked_purchase probes
--  14 B's 受付中 item  15 other group  16 past FY
--  17 受付中, used by the denial cases   18 受付済, applicant self-link success
--  19 受付済, lifecycle   20 受付済, rejection keeps links
--  21 受付中 with a purchase link (applicant edits)  22 受付済 + link (guard)
--  23 審査通過 + link (guard)  24 領収書受領済 + link (guard)  25 申請中 + link (guard)
--  26 受付中, no links   27 受付済 + link (send back, then applicant edits)
INSERT INTO public.subsidy_items (
  id, category, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, approved_amount, justification, status, ledger_mode,
  filing_locked
)
SELECT pg_temp.item(v.n),
  'activity', 'equipment', v.grp::uuid, v.applicant::uuid, v.fy, 'I215 item ' || v.n,
  10000, 8000, 'r', v.status::public.subsidy_status, v.mode, v.locked
FROM (VALUES
  (1, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'pending', 'linked', false),
  (2, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'accounting_received', 'linked', false),
  (3, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'application_in_progress', 'linked', false),
  (4, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'approved', 'linked', false),
  (5, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'receipt_received', 'linked', false),
  (6, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'receipt_submitted', 'linked', true),
  (7, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'paid', 'linked', false),
  (8, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'rejected', 'linked', false),
  (9, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'application_rejected', 'linked', false),
  (10, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'unexecuted', 'linked', false),
  (11, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'approved', 'legacy_virtual', false),
  (12, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'approved', 'linked', true),
  (13, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'approved', 'linked', false),
  (14, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000004', 2097, 'pending', 'linked', false),
  (15, 'e2153000-0000-4000-8000-000000000002', 'e2150000-0000-4000-8000-000000000001', 2097, 'pending', 'linked', false),
  (16, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2096, 'pending', 'linked', false),
  (17, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'pending', 'linked', false),
  (18, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'accounting_received', 'linked', false),
  (19, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'accounting_received', 'linked', false),
  (20, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'accounting_received', 'linked', false),
  (21, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'pending', 'linked', false),
  (22, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'accounting_received', 'linked', false),
  (23, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'approved', 'linked', false),
  (24, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'receipt_received', 'linked', false),
  (25, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'application_in_progress', 'linked', false),
  (26, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'pending', 'linked', false),
  (27, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001', 2097, 'accounting_received', 'linked', false)
) AS v(n, grp, applicant, fy, status, mode, locked);

-- 28: a soft-deleted own item.
INSERT INTO public.subsidy_items (
  id, category, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, approved_amount, justification, status, ledger_mode, deleted_at
) VALUES (pg_temp.item(28), 'activity', 'equipment', 'e2153000-0000-4000-8000-000000000001',
  'e2150000-0000-4000-8000-000000000001', 2097, 'I215 item 28', 10000, 8000, 'r', 'pending', 'linked', now());

-- Expenses: every one is a G expense in FY 2097 with a receipt unless noted.
--  prefix 0000000a: applicant link_existing probes (one per matrix item)
--  prefix 0000000b: 会計 probes   prefix 0000000c: admin probes
--  prefix 0000000d: single-purpose cases (see the labels)
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, transaction_kind, approval_status, created_by,
  approved_by, approved_at, receipt_url, deleted_at, subsidy_item_id
)
SELECT id, '2097-05-01', amount, 'I215 ' || label, 'e2153000-0000-4000-8000-000000000001', fy,
  'e2157000-0000-4000-8000-000000000001', kind, status::public.approval_status, creator::uuid,
  CASE WHEN status IN ('approved', 'refunded', 'rejected')
    THEN 'e2150000-0000-4000-8000-000000000002'::uuid END,
  CASE WHEN status IN ('approved', 'refunded', 'rejected') THEN now() END,
  receipt, CASE WHEN deleted THEN now() END, legacy_item
FROM (
  SELECT pg_temp.tx(p.prefix, n) AS id, -3000 AS amount, 'probe ' || p.prefix || n AS label,
    2097 AS fy, 'expense' AS kind, 'pending' AS status,
    'e2150000-0000-4000-8000-000000000001' AS creator,
    'e2150000-0000-4000-8000-000000000001/p.jpg' AS receipt, false AS deleted,
    NULL::uuid AS legacy_item
  FROM generate_series(1, 12) AS n, (VALUES ('0000000a00'), ('0000000b00'), ('0000000c00')) AS p(prefix)
  UNION ALL
  SELECT pg_temp.tx('0000000d00', v.n), v.amount, v.label, v.fy, v.kind, v.status, v.creator,
    v.receipt, v.deleted, v.legacy_item
  FROM (VALUES
    (1, -3000, 'A pending (denial base)', 2097, 'expense', 'pending', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', false, NULL::uuid),
    (2, -3000, 'B pending', 2097, 'expense', 'pending', 'e2150000-0000-4000-8000-000000000004', 'e2150000-0000-4000-8000-000000000004/p.jpg', false, NULL),
    (3, -3000, 'A approved', 2097, 'expense', 'approved', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', false, NULL),
    (4, -3000, 'A rejected', 2097, 'expense', 'rejected', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', false, NULL),
    (5, -3000, 'A refunded', 2097, 'expense', 'refunded', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', false, NULL),
    (6, -3000, 'A pending deleted', 2097, 'expense', 'pending', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', true, NULL),
    (7, -3000, 'A pending no receipt', 2097, 'expense', 'pending', 'e2150000-0000-4000-8000-000000000001', NULL, false, NULL),
    (8, 3000, 'A income', 2097, 'income', 'pending', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', false, NULL),
    (9, -3000, 'A pending past FY', 2096, 'expense', 'pending', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', false, NULL),
    (10, -3000, 'A pending legacy FK', 2097, 'expense', 'pending', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', false, pg_temp.item(11)),
    (11, -3000, 'A pending (stale version)', 2097, 'expense', 'pending', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', false, NULL),
    (12, -3000, 'A pending (over allocation)', 2097, 'expense', 'pending', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', false, NULL),
    (13, -3000, 'A pending (mixed items)', 2097, 'expense', 'pending', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', false, NULL),
    (14, -3000, 'A pending (other member item)', 2097, 'expense', 'pending', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', false, NULL),
    (15, -3000, 'A pending (other group item)', 2097, 'expense', 'pending', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', false, NULL),
    (16, -3000, 'A pending (second attachment)', 2097, 'expense', 'pending', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', false, NULL),
    (17, -3000, 'A pending (flag off)', 2097, 'expense', 'pending', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', false, NULL),
    (18, -3000, 'A pending (self-link success)', 2097, 'expense', 'pending', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', false, NULL),
    (19, -12000, 'A pending (lifecycle)', 2097, 'expense', 'pending', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', false, NULL),
    (20, -5000, 'A pending (rejection)', 2097, 'expense', 'pending', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', false, NULL),
    (21, -3000, 'A pending (item 21 link)', 2097, 'expense', 'pending', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', false, NULL),
    (22, -3000, 'A pending (item 22 link)', 2097, 'expense', 'pending', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', false, NULL),
    (23, -3000, 'A pending (item 23 link)', 2097, 'expense', 'pending', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', false, NULL),
    (24, -3000, 'A pending (item 24 link)', 2097, 'expense', 'pending', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', false, NULL),
    (25, -3000, 'A pending (item 25 link)', 2097, 'expense', 'pending', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', false, NULL),
    (27, -3000, 'A pending (item 27 link)', 2097, 'expense', 'pending', 'e2150000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg', false, NULL)
  ) AS v(n, amount, label, fy, kind, status, creator, receipt, deleted, legacy_item)
) AS rows;
-- Links that exist before the tests (items with purchases already attached).
INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
SELECT pg_temp.item(v.item), pg_temp.tx('0000000d00', v.tx), 'purchase', 3000,
  'e2150000-0000-4000-8000-000000000002'
FROM (VALUES (21, 21), (22, 22), (23, 23), (24, 24), (25, 25), (27, 27)) AS v(item, tx);

UPDATE public.system_config SET value = 'true' WHERE key = 'subsidy_linked_ledger_enabled';
SET CONSTRAINTS ALL IMMEDIATE;

-- ---------------------------------------------------------------------------
-- A. Catalog: attributes of the five replaced functions
-- ---------------------------------------------------------------------------
SELECT is(
  (SELECT count(*) FROM pg_catalog.pg_proc AS p JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname IN ('link_existing_subsidy_purchase', 'update_own_subsidy_item')),
  2::bigint, 'one overload each of link_existing_subsidy_purchase and update_own_subsidy_item');
SELECT ok(
  (SELECT bool_and(p.prosecdef AND p.proconfig @> ARRAY['search_path=""']
     AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
     AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
     AND has_function_privilege('authenticated', p.oid, 'EXECUTE'))
   FROM pg_catalog.pg_proc AS p JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname IN ('link_existing_subsidy_purchase', 'update_own_subsidy_item')),
  'both public RPCs: definer, empty search path, postgres owner, authenticated only');
SELECT ok(
  (SELECT bool_and(NOT p.prosecdef AND p.proconfig @> ARRAY['search_path=""']
     AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
     AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
     AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE'))
   FROM pg_catalog.pg_proc AS p JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
   WHERE n.nspname = 'private'
     AND p.proname IN ('subsidy_purchase_assert_items_allocatable', 'guard_subsidy_items_linked_content',
                       'classify_linked_subsidy_status')),
  'private helpers: invoker, empty search path, postgres owner, not callable by API roles');
SELECT is(
  (SELECT count(*) FROM pg_catalog.pg_proc AS p JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
   WHERE n.nspname = 'private'
     AND p.proname IN ('subsidy_purchase_assert_items_allocatable', 'guard_subsidy_items_linked_content',
                       'classify_linked_subsidy_status')),
  3::bigint, 'one overload each of the three private helpers');
SELECT ok(
  (SELECT p.prosrc LIKE '%v_grant_stats%' AND p.prosrc LIKE '%v_historical_grant_count > 0%AND p_from NOT IN (%'
     AND p.prosrc NOT LIKE '%v_purchase_link_count + v_historical_grant_count > 0%'
   FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'private.classify_linked_subsidy_status(uuid,public.subsidy_status,public.subsidy_status,integer,boolean,integer,integer,text,boolean,boolean,boolean,jsonb,bigint,bigint,integer)'::regprocedure),
  'the classifier keeps the PR7 grant rules and carries the narrowed O6 rule');

-- #183: a JWT caller can attach a receipt path only when a real Storage object exists.
INSERT INTO storage.objects (bucket_id, name, owner, metadata) VALUES
  ('receipts', 'e2150000-0000-4000-8000-000000000001/p.jpg', NULL,
   '{"mimetype":"image/jpeg","size":1}');

-- ---------------------------------------------------------------------------
-- B. Allow / deny matrix: 12 item states x 5 operations
-- ---------------------------------------------------------------------------
-- Every probe runs in its own subtransaction; a success persists, a refusal
-- rolls back and reports its error key.
CREATE FUNCTION pg_temp.probe(p_op text, p_n integer) RETURNS text
LANGUAGE plpgsql AS $$
DECLARE
  v_item uuid := pg_temp.item(p_n);
  v_base uuid := pg_temp.item(13);
  v_tx uuid;
BEGIN
  IF p_op = 'applicant_record' THEN
    PERFORM pg_temp.act('e2150000-0000-4000-8000-000000000001');
    PERFORM public.record_subsidy_purchase(gen_random_uuid(),
      pg_temp.purchase('2097-06-01', 1000, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg'),
      jsonb_build_array(pg_temp.alloc(v_item, 500)), pg_temp.exp(v_item));
  ELSIF p_op = 'applicant_link_existing' THEN
    PERFORM pg_temp.act('e2150000-0000-4000-8000-000000000001');
    v_tx := pg_temp.tx('0000000a00', p_n);
    PERFORM public.link_existing_subsidy_purchase(v_tx, pg_temp.txv(v_tx),
      jsonb_build_array(pg_temp.alloc(v_item, 1000)), pg_temp.exp(v_item));
  ELSIF p_op = 'accounting_link_existing' THEN
    PERFORM pg_temp.act('e2150000-0000-4000-8000-000000000002');
    v_tx := pg_temp.tx('0000000b00', p_n);
    PERFORM public.link_existing_subsidy_purchase(v_tx, pg_temp.txv(v_tx),
      jsonb_build_array(pg_temp.alloc(v_item, 1000)), pg_temp.exp(v_item));
  ELSIF p_op = 'admin_link_existing' THEN
    PERFORM pg_temp.act('e2150000-0000-4000-8000-000000000003');
    v_tx := pg_temp.tx('0000000c00', p_n);
    PERFORM public.link_existing_subsidy_purchase(v_tx, pg_temp.txv(v_tx),
      jsonb_build_array(pg_temp.alloc(v_item, 1000)), pg_temp.exp(v_item));
  ELSIF p_op = 'applicant_update_linked' THEN
    PERFORM pg_temp.act('e2150000-0000-4000-8000-000000000001');
    v_tx := gen_random_uuid();
    PERFORM public.record_subsidy_purchase(v_tx,
      pg_temp.purchase('2097-06-01', 3000, 'e2153000-0000-4000-8000-000000000001', 'e2150000-0000-4000-8000-000000000001/p.jpg'),
      jsonb_build_array(pg_temp.alloc(v_base, 500)), pg_temp.exp(v_base));
    PERFORM public.update_linked_purchase(v_tx, pg_temp.txv(v_tx), '{}'::jsonb,
      jsonb_build_array(pg_temp.alloc(v_base, 500), pg_temp.alloc(v_item, 500)),
      pg_temp.exp(v_base, v_item), NULL);
  END IF;
  RETURN 'ok';
EXCEPTION WHEN OTHERS THEN
  RETURN SQLERRM;
END;
$$;

CREATE TEMP TABLE i215_expected(n integer PRIMARY KEY, label text, expected text) ON COMMIT DROP;
INSERT INTO i215_expected VALUES
  (1, '受付中', 'ok'),
  (2, '受付済', 'ok'),
  (3, '申請中', 'ok'),
  (4, '審査通過', 'ok'),
  (5, '領収書受領済', 'subsidy_transition_consult_required'),
  (6, '領収書提出済 (filing lock)', 'subsidy_purchase_locked'),
  (7, '受領済', 'subsidy_purchase_locked'),
  (8, '却下', 'subsidy_purchase_state_invalid'),
  (9, '申請拒否', 'subsidy_purchase_state_invalid'),
  (10, '未執行', 'subsidy_purchase_state_invalid'),
  (11, 'legacy_virtual', 'subsidy_purchase_state_invalid'),
  (12, '審査通過 + filing lock', 'subsidy_purchase_locked');
CREATE TEMP TABLE i215_ops(op text PRIMARY KEY) ON COMMIT DROP;
INSERT INTO i215_ops VALUES ('applicant_record'), ('applicant_link_existing'),
  ('accounting_link_existing'), ('admin_link_existing'), ('applicant_update_linked');

GRANT SELECT ON i215_expected, i215_ops TO authenticated;
SET LOCAL ROLE authenticated;
CREATE TEMP TABLE i215_matrix ON COMMIT DROP AS
SELECT e.n, e.label, o.op, e.expected, pg_temp.probe(o.op, e.n) AS got
FROM i215_expected AS e CROSS JOIN i215_ops AS o;
RESET ROLE;

SELECT is((SELECT count(*) FROM i215_matrix), 60::bigint, 'the matrix covers 12 item states x 5 operations');
SELECT is(
  (SELECT string_agg(m.op || '/' || m.label || ': ' || m.got || ' (want ' || m.expected || ')', '; ' ORDER BY m.n, m.op)
   FROM i215_matrix AS m WHERE m.got IS DISTINCT FROM m.expected),
  NULL, 'every item state x operation matches the allow/deny matrix');
SELECT is(
  (SELECT count(*) FROM i215_matrix AS m WHERE m.expected = 'ok' AND m.got = 'ok'),
  20::bigint, 'the four working states (受付中 / 受付済 / 申請中 / 審査通過) accept every operation');

-- ---------------------------------------------------------------------------
-- C. Applicant link_existing_subsidy_purchase: denials (item 17, 受付中)
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('e2150000-0000-4000-8000-000000000001');
SELECT throws_ok(format($$SELECT public.link_existing_subsidy_purchase(%L, 1,
    jsonb_build_array(pg_temp.alloc(pg_temp.item(17), 1000)), pg_temp.exp(pg_temp.item(17)))$$, t.id),
  t.code, t.msg, t.label)
FROM (VALUES
  (pg_temp.tx('0000000d00', 2), '42501', 'subsidy_purchase_permission_denied', 'applicant cannot attach another member''s expense'),
  (pg_temp.tx('0000000d00', 3), '42501', 'subsidy_purchase_permission_denied', 'applicant cannot attach their own approved expense'),
  (pg_temp.tx('0000000d00', 4), '42501', 'subsidy_purchase_permission_denied', 'applicant cannot attach their own rejected expense'),
  (pg_temp.tx('0000000d00', 5), '42501', 'subsidy_purchase_permission_denied', 'applicant cannot attach their own refunded expense'),
  (pg_temp.tx('0000000d00', 6), 'P0002', 'subsidy_purchase_not_found', 'a deleted expense is not found'),
  (pg_temp.tx('0000000d00', 7), '22023', 'subsidy_receipt_required', 'an expense without a receipt cannot be attached'),
  (pg_temp.tx('0000000d00', 8), '22023', 'subsidy_purchase_state_invalid', 'income cannot be attached'),
  (pg_temp.tx('0000000d00', 9), '42501', 'subsidy_past_year_denied', 'a past-year expense cannot be attached by an applicant'),
  (pg_temp.tx('0000000d00', 10), '22023', 'subsidy_purchase_state_invalid', 'a legacy-linked expense cannot be attached')
) AS t(id, code, msg, label);
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase(pg_temp.tx('0000000d00', 1), 1,
    jsonb_build_array(pg_temp.alloc(pg_temp.item(17), 1000)),
    jsonb_build_array(jsonb_build_object('id', pg_temp.item(17), 'status', 'pending', 'version', 99)))$$,
  '55000', 'subsidy_status_conflict', 'a stale item version conflicts');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase(pg_temp.tx('0000000d00', 1), 1,
    jsonb_build_array(pg_temp.alloc(pg_temp.item(28), 1000)), '[]'::jsonb)$$,
  'P0002', 'subsidy_item_not_found', 'a soft-deleted item is not found');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase(pg_temp.tx('0000000d00', 11), 5,
    jsonb_build_array(pg_temp.alloc(pg_temp.item(17), 1000)), pg_temp.exp(pg_temp.item(17)))$$,
  '55000', 'subsidy_purchase_conflict', 'a stale transaction version conflicts');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase(pg_temp.tx('0000000d00', 3), 99,
    jsonb_build_array(pg_temp.alloc(pg_temp.item(17), 1000)), pg_temp.exp(pg_temp.item(17)))$$,
  '55000', 'subsidy_purchase_conflict', 'a stale version conflicts before the owner gate answers (decided after the applicant read it)');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase(pg_temp.tx('0000000d00', 12), 1,
    jsonb_build_array(pg_temp.alloc(pg_temp.item(17), 3001)), pg_temp.exp(pg_temp.item(17)))$$,
  '22023', 'subsidy_purchase_allocation_exceeded', 'the breakdown cannot exceed the receipt amount');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase(pg_temp.tx('0000000d00', 13), 1,
    jsonb_build_array(pg_temp.alloc(pg_temp.item(17), 1000), pg_temp.alloc(pg_temp.item(14), 1000)),
    pg_temp.exp(pg_temp.item(17), pg_temp.item(14)))$$,
  '42501', 'subsidy_purchase_permission_denied', 'own item plus another member''s item is denied');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase(pg_temp.tx('0000000d00', 14), 1,
    jsonb_build_array(pg_temp.alloc(pg_temp.item(14), 1000)), pg_temp.exp(pg_temp.item(14)))$$,
  '42501', 'subsidy_purchase_permission_denied', 'another member''s item is denied');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase(pg_temp.tx('0000000d00', 15), 1,
    jsonb_build_array(pg_temp.alloc(pg_temp.item(15), 1000)), pg_temp.exp(pg_temp.item(15)))$$,
  '22023', 'subsidy_invalid_input', 'an item of another accounting group is refused');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase(pg_temp.tx('0000000d00', 1), 1,
    jsonb_build_array(pg_temp.alloc(pg_temp.item(16), 1000)), pg_temp.exp(pg_temp.item(16)))$$,
  '42501', 'subsidy_past_year_denied', 'a past-year item cannot be linked by an applicant');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase(pg_temp.tx('0000000d00', 1), 1,
    jsonb_build_array(pg_temp.alloc(pg_temp.item(4), 1000)), '[]'::jsonb)$$,
  '55000', 'subsidy_purchase_conflict', 'missing expected item versions are a conflict');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase(gen_random_uuid(), 1,
    jsonb_build_array(pg_temp.alloc(pg_temp.item(17), 1000)), pg_temp.exp(pg_temp.item(17)))$$,
  'P0002', 'subsidy_purchase_not_found', 'a missing expense is not found');
SELECT pg_temp.act('e2150000-0000-4000-8000-000000000004');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase(pg_temp.tx('0000000d00', 1), 1,
    jsonb_build_array(pg_temp.alloc(pg_temp.item(17), 1000)), pg_temp.exp(pg_temp.item(17)))$$,
  '42501', 'subsidy_purchase_permission_denied', 'another member cannot attach A''s pending expense');
SELECT pg_temp.act('e2150000-0000-4000-8000-000000000005');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase(pg_temp.tx('0000000d00', 1), 1,
    jsonb_build_array(pg_temp.alloc(pg_temp.item(17), 1000)), pg_temp.exp(pg_temp.item(17)))$$,
  '42501', 'subsidy_purchase_permission_denied', 'Tier 7 is denied despite the 会計 role');
SELECT pg_temp.act('e2150000-0000-4000-8000-000000000006', '{"app_metadata":{"must_change_password":true}}');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase(pg_temp.tx('0000000d00', 1), 1,
    jsonb_build_array(pg_temp.alloc(pg_temp.item(17), 1000)), pg_temp.exp(pg_temp.item(17)))$$,
  '42501', 'subsidy_password_change_required', 'a password-pending member is denied');
RESET ROLE;
SET LOCAL ROLE anon;
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase(gen_random_uuid(), 1, '[]'::jsonb, '[]'::jsonb)$$,
  '42501', NULL, 'anon cannot execute link_existing_subsidy_purchase');
RESET ROLE;

-- Flag off: the applicant branch stays behind the feature flag.
UPDATE public.system_config SET value = 'false' WHERE key = 'subsidy_linked_ledger_enabled';
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('e2150000-0000-4000-8000-000000000001');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase(pg_temp.tx('0000000d00', 17), 1,
    jsonb_build_array(pg_temp.alloc(pg_temp.item(17), 1000)), pg_temp.exp(pg_temp.item(17)))$$,
  '42501', 'subsidy_linked_feature_disabled', 'flag off: the applicant cannot attach');
RESET ROLE;
UPDATE public.system_config SET value = 'true' WHERE key = 'subsidy_linked_ledger_enabled';

SELECT is(
  (SELECT count(*) FROM public.subsidy_item_links
   WHERE transaction_id IN (SELECT pg_temp.tx('0000000d00', n) FROM generate_series(1, 20) AS n)),
  0::bigint, 'none of the refused applicant attachments left a link');

-- ---------------------------------------------------------------------------
-- D. Applicant link_existing_subsidy_purchase: success on item 18 (受付済)
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE i215_result(label text PRIMARY KEY, body jsonb) ON COMMIT DROP;
GRANT ALL ON i215_result TO authenticated;
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('e2150000-0000-4000-8000-000000000001');
INSERT INTO i215_result SELECT 'self-link', public.link_existing_subsidy_purchase(pg_temp.tx('0000000d00', 18), 1,
  jsonb_build_array(pg_temp.alloc(pg_temp.item(18), 3000)), pg_temp.exp(pg_temp.item(18)));
RESET ROLE;
SELECT is((SELECT body ->> 'transaction_version' FROM i215_result WHERE label = 'self-link'), '2',
  'the applicant link bumps the transaction version exactly once');
SELECT ok(EXISTS (SELECT 1 FROM public.transactions WHERE id = pg_temp.tx('0000000d00', 18)
  AND approval_status = 'pending' AND approved_by IS NULL
  AND created_by = 'e2150000-0000-4000-8000-000000000001' AND subsidy_purchase_revision = 1
  AND amount = -3000 AND receipt_url = 'e2150000-0000-4000-8000-000000000001/p.jpg'),
  'the expense stays pending with its creator, amount and receipt');
SELECT ok(EXISTS (SELECT 1 FROM public.subsidy_item_links
  WHERE transaction_id = pg_temp.tx('0000000d00', 18) AND subsidy_item_id = pg_temp.item(18)
    AND role = 'purchase' AND allocated_amount = 3000
    AND created_by = 'e2150000-0000-4000-8000-000000000001'),
  'one purchase link was created by the applicant');
SELECT is((SELECT status::text || '/' || version::text FROM public.subsidy_items WHERE id = pg_temp.item(18)),
  'accounting_received/2', 'the 受付済 item keeps its status and moves one version');
SELECT ok(EXISTS (
    SELECT 1 FROM public.audit_logs
    WHERE record_id = pg_temp.tx('0000000d00', 18)::text AND source = 'db_rpc'
      AND new_data -> '_rpc' ->> 'name' = 'link_existing_subsidy_purchase'
      AND new_data -> '_rpc' ->> 'actor_scope' = 'owner'
      AND new_data -> '_rpc' ->> 'approval_preserved' = 'false'
      AND new_data -> '_rpc' -> 'items_before' -> 0 ->> 'status' = 'accounting_received'),
  'one audit row records the owner scope and the pre-approval item status');
SELECT is((SELECT count(*) FROM public.audit_logs
  WHERE record_id = pg_temp.tx('0000000d00', 18)::text AND source = 'db_rpc'), 1::bigint,
  'exactly one RPC audit row for the applicant attachment');
SELECT ok(EXISTS (
    SELECT 1 FROM public.audit_logs
    WHERE record_id = pg_temp.tx('0000000b00', 1)::text AND source = 'db_rpc'
      AND new_data -> '_rpc' ->> 'name' = 'link_existing_subsidy_purchase'
      AND new_data -> '_rpc' ->> 'actor_scope' = 'manager'),
  '会計 attachments are audited with the manager scope');

-- A second attachment by the applicant is refused (first attachment only);
-- the 会計 path may still change an existing breakdown.
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('e2150000-0000-4000-8000-000000000001');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase(pg_temp.tx('0000000d00', 18), 2,
    jsonb_build_array(pg_temp.alloc(pg_temp.item(18), 2000)), pg_temp.exp(pg_temp.item(18)))$$,
  '22023', 'subsidy_purchase_state_invalid', 'an applicant cannot re-attach an already linked expense');
SELECT pg_temp.act('e2150000-0000-4000-8000-000000000002');
SELECT lives_ok($$SELECT public.link_existing_subsidy_purchase(pg_temp.tx('0000000d00', 18), 2,
    jsonb_build_array(pg_temp.alloc(pg_temp.item(18), 2000)), pg_temp.exp(pg_temp.item(18)))$$,
  '会計 can still change the breakdown of a linked expense');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- E. Lifecycle: link at 受付済, then 申請中, 審査通過, approval, 領収書受領済
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('e2150000-0000-4000-8000-000000000001');
SELECT lives_ok($$SELECT public.link_existing_subsidy_purchase(pg_temp.tx('0000000d00', 19), 1,
    jsonb_build_array(pg_temp.alloc(pg_temp.item(19), 10000)), pg_temp.exp(pg_temp.item(19)))$$,
  'lifecycle: the applicant links a 12,000 expense to a 受付済 item');
SELECT pg_temp.act('e2150000-0000-4000-8000-000000000002');
SELECT is((pg_temp.st(pg_temp.item(19), 'application_in_progress', NULL, false) ->> 'applied'), 'true',
  'lifecycle: 受付済 to 申請中 executes with the link in place');
SELECT is((pg_temp.st(pg_temp.item(19), 'approved', NULL, false, 8000) ->> 'applied'), 'true',
  'lifecycle: 申請中 to 審査通過 executes with the approved amount');
SELECT is((public.decide_linked_purchase(pg_temp.tx('0000000d00', 19), pg_temp.txv(pg_temp.tx('0000000d00', 19)),
    'approve', NULL, '[]'::jsonb, pg_temp.exp(pg_temp.item(19)), NULL) ->> 'approval_status'),
  'approved', 'lifecycle: 会計 approves the purchase linked before 審査通過');
SELECT is((pg_temp.st(pg_temp.item(19), 'receipt_received', NULL, true) ->> 'can_execute'), 'true',
  'lifecycle: the pre-approval link counts as receipt evidence');
SELECT is((pg_temp.st(pg_temp.item(19), 'receipt_received', NULL, false) ->> 'applied'), 'true',
  'lifecycle: 審査通過 to 領収書受領済 executes');
SELECT pg_temp.act('e2150000-0000-4000-8000-000000000001');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase(pg_temp.tx('0000000d00', 1), 1,
    jsonb_build_array(pg_temp.alloc(pg_temp.item(19), 1000)), pg_temp.exp(pg_temp.item(19)))$$,
  '42501', 'subsidy_transition_consult_required', 'lifecycle: once 領収書受領済 the item takes no new link');
RESET ROLE;
SELECT is((SELECT status::text FROM public.subsidy_items WHERE id = pg_temp.item(19)), 'receipt_received',
  'lifecycle: the item ended in 領収書受領済');

-- ---------------------------------------------------------------------------
-- F. Rejection keeps the links; the purchase stays an ordinary expense
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.usage() RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE((SELECT u.expenses || '/' || u.pending || '/' || u.income
    FROM public.get_budget_usage(2097) AS u
    WHERE u.accounting_group_id = 'e2153000-0000-4000-8000-000000000001'), '0/0/0');
$$;
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('e2150000-0000-4000-8000-000000000001');
SELECT lives_ok($$SELECT public.link_existing_subsidy_purchase(pg_temp.tx('0000000d00', 20), 1,
    jsonb_build_array(pg_temp.alloc(pg_temp.item(20), 5000)), pg_temp.exp(pg_temp.item(20)))$$,
  'rejection: the applicant links a pending expense to a 受付済 item');
SELECT pg_temp.act('e2150000-0000-4000-8000-000000000002');
CREATE TEMP TABLE i215_usage_before ON COMMIT DROP AS SELECT pg_temp.usage() AS v;
CREATE TEMP TABLE i215_links_before ON COMMIT DROP AS
SELECT jsonb_agg(to_jsonb(l) ORDER BY l.id) AS rows FROM public.subsidy_item_links AS l
WHERE l.subsidy_item_id = pg_temp.item(20);
SELECT throws_ok($$SELECT pg_temp.st(pg_temp.item(20), 'rejected', NULL, false)$$,
  '22023', 'subsidy_reason_required', 'rejection: 却下 needs a reason');
SELECT is((pg_temp.st(pg_temp.item(20), 'rejected', '支援課の判断', true) -> 'warnings'),
  '["linked_purchases_preserved"]'::jsonb, 'rejection: the preview warns that the links are kept');
SELECT is((pg_temp.st(pg_temp.item(20), 'rejected', '支援課の判断', false) ->> 'applied'), 'true',
  'rejection: 受付済 to 却下 executes with a reason');
SELECT is(pg_temp.usage(), (SELECT v FROM i215_usage_before),
  'rejection: get_budget_usage is unchanged');
RESET ROLE;
SELECT is((SELECT status::text FROM public.subsidy_items WHERE id = pg_temp.item(20)), 'rejected',
  'rejection: the item is 却下');
SELECT is(
  (SELECT jsonb_agg(to_jsonb(l) ORDER BY l.id) FROM public.subsidy_item_links AS l
   WHERE l.subsidy_item_id = pg_temp.item(20)),
  (SELECT rows FROM i215_links_before), 'rejection: the link rows are byte-identical');
SELECT is((SELECT approval_status::text FROM public.transactions WHERE id = pg_temp.tx('0000000d00', 20)), 'pending',
  'rejection: the purchase is still pending');
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('e2150000-0000-4000-8000-000000000002');
SELECT is((public.decide_linked_purchase(pg_temp.tx('0000000d00', 20), pg_temp.txv(pg_temp.tx('0000000d00', 20)),
    'approve', NULL, '[]'::jsonb, pg_temp.exp(pg_temp.item(20)), NULL) ->> 'approval_status'),
  'approved', 'rejection: the purchase of a rejected item can still be approved');
SELECT pg_temp.act('e2150000-0000-4000-8000-000000000001');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase(pg_temp.tx('0000000d00', 1), 1,
    jsonb_build_array(pg_temp.alloc(pg_temp.item(20), 1000)), pg_temp.exp(pg_temp.item(20)))$$,
  '22023', 'subsidy_purchase_state_invalid', 'rejection: a 却下 item takes no new link');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- G. update_own_subsidy_item: group locked once linked, 申請額 free at 受付中
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('e2150000-0000-4000-8000-000000000001');
SELECT throws_ok($$SELECT public.update_own_subsidy_item(pg_temp.item(21), 'pending',
    '{"accounting_group_id":"e2153000-0000-4000-8000-000000000002"}'::jsonb)$$,
  '42501', 'subsidy_item_linked_content_locked',
  'the applicant cannot change the group of a 受付中 item that has a purchase link');
SELECT lives_ok($$SELECT public.update_own_subsidy_item(pg_temp.item(21), 'pending',
    '{"accounting_group_id":"e2153000-0000-4000-8000-000000000001","name":"renamed"}'::jsonb)$$,
  'repeating the current group on a linked item is not a change');
SELECT lives_ok($$SELECT public.update_own_subsidy_item(pg_temp.item(21), 'pending',
    '{"requested_amount":12000}'::jsonb)$$,
  'the applicant can change the requested amount of a 受付中 item with a purchase link');
SELECT lives_ok($$SELECT public.update_own_subsidy_item(pg_temp.item(26), 'pending',
    '{"accounting_group_id":"e2153000-0000-4000-8000-000000000002"}'::jsonb)$$,
  'the group of a linked-mode item without links is still editable');
SELECT throws_ok($$SELECT public.update_own_subsidy_item(pg_temp.item(21), 'pending',
    '{"accounting_group_id":"not-a-uuid"}'::jsonb)$$,
  '22023', 'Invalid accounting group id', 'a malformed group id keeps its own error');
RESET ROLE;
SELECT is((SELECT requested_amount::text || '/' || name || '/' || accounting_group_id::text
    FROM public.subsidy_items WHERE id = pg_temp.item(21)),
  '12000/renamed/e2153000-0000-4000-8000-000000000001', 'item 21 kept its group and took the new amount');
SELECT is((SELECT accounting_group_id::text FROM public.subsidy_items WHERE id = pg_temp.item(26)),
  'e2153000-0000-4000-8000-000000000002', 'the link-less item moved to the other group');

-- ---------------------------------------------------------------------------
-- H. Content guard (会計, Data API): 申請額 free before 審査通過, rest locked
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('e2150000-0000-4000-8000-000000000002');
SELECT lives_ok(
  format('UPDATE public.subsidy_items SET requested_amount = 9000 WHERE id = %L', pg_temp.item(v.n)),
  '会計 can change the requested amount of a ' || v.label || ' item that has a purchase link')
FROM (VALUES (21, '受付中'), (22, '受付済'), (25, '申請中')) AS v(n, label);
SELECT throws_ok(
  format('UPDATE public.subsidy_items SET requested_amount = 9000 WHERE id = %L', pg_temp.item(v.n)),
  '42501', 'subsidy_item_linked_content_locked',
  '会計 cannot change the requested amount of a ' || v.label || ' item that has a purchase link')
FROM (VALUES (23, '審査通過'), (24, '領収書受領済')) AS v(n, label);
SELECT throws_ok(
  pg_catalog.format('UPDATE public.subsidy_items SET %I = %s WHERE id = %L', v.col, v.val, pg_temp.item(22)),
  '42501', 'subsidy_item_linked_content_locked',
  '会計 cannot change ' || v.col || ' of a 受付済 item that has a purchase link')
FROM (VALUES
  ('accounting_group_id', '''e2153000-0000-4000-8000-000000000002'''),
  ('applicant_id', '''e2150000-0000-4000-8000-000000000004'''),
  ('fiscal_year_id', '2096')
) AS v(col, val);
SELECT lives_ok(
  format('UPDATE public.subsidy_items SET requested_amount = 9000 WHERE id = %L', pg_temp.item(26)),
  '会計 can change the requested amount of an item without links');
RESET ROLE;
SELECT is(
  (SELECT string_agg(si.requested_amount::text, ',' ORDER BY si.id) FROM public.subsidy_items AS si
   WHERE si.id IN (SELECT pg_temp.item(n) FROM unnest(ARRAY[21, 22, 25]) AS n)),
  '9000,9000,9000', 'the three pre-approval amounts changed');
SELECT is(
  (SELECT string_agg(si.requested_amount::text, ',' ORDER BY si.id) FROM public.subsidy_items AS si
   WHERE si.id IN (SELECT pg_temp.item(n) FROM unnest(ARRAY[23, 24]) AS n)),
  '10000,10000', 'the 審査通過 and 領収書受領済 amounts did not change');

-- ---------------------------------------------------------------------------
-- I. O6 send-back, then the applicant edits (item 27: 受付済 + purchase link)
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('e2150000-0000-4000-8000-000000000002');
SELECT is((pg_temp.st(pg_temp.item(27), 'pending', '申請内容の修正をお願いします', false) ->> 'applied'), 'true',
  '会計 sends a linked 受付済 item back to 受付中 with a reason');
SELECT pg_temp.act('e2150000-0000-4000-8000-000000000001');
SELECT lives_ok($$SELECT public.update_own_subsidy_item(pg_temp.item(27), 'pending',
    '{"requested_amount":7000}'::jsonb)$$,
  'after the send-back the applicant edits the requested amount');
SELECT throws_ok($$SELECT public.update_own_subsidy_item(pg_temp.item(27), 'pending',
    '{"accounting_group_id":"e2153000-0000-4000-8000-000000000002"}'::jsonb)$$,
  '42501', 'subsidy_item_linked_content_locked', 'after the send-back the group stays locked');
SELECT pg_temp.act('e2150000-0000-4000-8000-000000000002');
SELECT throws_ok($$SELECT pg_temp.st(pg_temp.item(23), 'pending', '戻す', false)$$,
  '42501', 'subsidy_transition_consult_required',
  'an item at 審査通過 with a purchase link still cannot return to 受付中');
RESET ROLE;
SELECT is((SELECT status::text || '/' || requested_amount::text FROM public.subsidy_items WHERE id = pg_temp.item(27)),
  'pending/7000', 'item 27 is 受付中 with the applicant''s new amount');
SELECT is((SELECT count(*) FROM public.subsidy_item_links WHERE subsidy_item_id = pg_temp.item(27)), 1::bigint,
  'the purchase link survived the send-back');

SELECT * FROM finish();
ROLLBACK;
