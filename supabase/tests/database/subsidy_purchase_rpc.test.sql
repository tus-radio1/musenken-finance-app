-- pgTAP: Issue #90 PR5a. Subsidy purchase RPCs, transaction versions, item
-- purchase revisions, create idempotency and combined receipt confirmation.
-- Spec: .claude/docs/plans/subsidy-pr5-spec.md section 7.1.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT no_plan();

-- ---------------------------------------------------------------------------
-- Helpers (session-local; definer helpers read fixture state for the calls)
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

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------
-- Users: 01 applicant A, 02 会計, 03 admin, 04 applicant B, 05 Tier 7 + 会計,
-- 06 password pending + 会計, 07 no profile, 08 deleted profile + 会計,
-- 09 outsider of team T, 10 second 会計, 11 team T member.
INSERT INTO auth.users (id, email)
SELECT ('c5000000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid,
       'pr5-user-' || n || '@example.test'
FROM generate_series(1, 11) AS n;
INSERT INTO public.profiles (id, name, student_number, grade)
SELECT u.id, 'PR5 ' || right(u.id::text, 2), '99500' || right(u.id::text, 2), 2
FROM auth.users AS u
WHERE u.id::text LIKE 'c5000000-0000-4000-8000-%'
  AND u.id <> 'c5000000-0000-4000-8000-000000000007'
ON CONFLICT (id) DO NOTHING;
UPDATE public.profiles SET deleted_at = now() WHERE id = 'c5000000-0000-4000-8000-000000000008';

INSERT INTO public.accounting_groups (id, name, type) VALUES
  ('c5300000-0000-4000-8000-000000000001', 'PR5 group G', 'general'),
  ('c5300000-0000-4000-8000-000000000002', 'PR5 group G2', 'general'),
  ('c5300000-0000-4000-8000-000000000003', 'PR5 team T', 'team');
INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('c5100000-0000-4000-8000-000000000001', 'PR5 member', 'general', NULL),
  ('c5100000-0000-4000-8000-000000000002', '会計', 'accounting', NULL),
  ('c5100000-0000-4000-8000-000000000003', 'PR5 admin', 'admin', NULL),
  ('c5100000-0000-4000-8000-000000000004', '仮部員', 'general', NULL),
  ('c5100000-0000-4000-8000-000000000005', 'PR5 team member', 'general', 'c5300000-0000-4000-8000-000000000003');
INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('c5000000-0000-4000-8000-000000000001', 'c5100000-0000-4000-8000-000000000001'),
  ('c5000000-0000-4000-8000-000000000002', 'c5100000-0000-4000-8000-000000000002'),
  ('c5000000-0000-4000-8000-000000000003', 'c5100000-0000-4000-8000-000000000003'),
  ('c5000000-0000-4000-8000-000000000004', 'c5100000-0000-4000-8000-000000000001'),
  ('c5000000-0000-4000-8000-000000000005', 'c5100000-0000-4000-8000-000000000002'),
  ('c5000000-0000-4000-8000-000000000005', 'c5100000-0000-4000-8000-000000000004'),
  ('c5000000-0000-4000-8000-000000000006', 'c5100000-0000-4000-8000-000000000002'),
  ('c5000000-0000-4000-8000-000000000008', 'c5100000-0000-4000-8000-000000000002'),
  ('c5000000-0000-4000-8000-000000000009', 'c5100000-0000-4000-8000-000000000001'),
  ('c5000000-0000-4000-8000-000000000010', 'c5100000-0000-4000-8000-000000000002'),
  ('c5000000-0000-4000-8000-000000000011', 'c5100000-0000-4000-8000-000000000005');

UPDATE public.fiscal_years SET is_current = false WHERE is_current;
INSERT INTO public.fiscal_years (year, start_date, end_date, is_current) VALUES
  (2096, DATE '2096-04-01', DATE '2097-03-31', false),
  (2097, DATE '2097-04-01', DATE '2098-03-31', true);

-- 01 is the default cash wallet (lowest display order), 02 bank, 03 inactive.
INSERT INTO public.financial_accounts (id, name, type, is_active, display_order) VALUES
  ('c5700000-0000-4000-8000-000000000001', 'PR5 cash', 'cash', true, -1000),
  ('c5700000-0000-4000-8000-000000000002', 'PR5 bank', 'bank', true, -999),
  ('c5700000-0000-4000-8000-000000000003', 'PR5 retired cash', 'cash', false, -1001);

-- Items (group G, FY 2097, linked, approved, applicant A, requested 10000,
-- approved 8000 unless noted). All inserted final, so every version is 1.
INSERT INTO public.subsidy_items (
  id, category, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, approved_amount, justification, status, ledger_mode,
  filing_locked
)
SELECT ('c5500000-0000-4000-8000-0000000000' || lpad(v.n::text, 2, '0'))::uuid,
  'activity', 'equipment', v.grp::uuid, v.applicant::uuid, v.fy, 'PR5 item ' || v.n,
  v.requested, 8000, 'r', v.status::public.subsidy_status, v.mode, v.locked
FROM (VALUES
  (1, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001', 2097, 10000, 'approved', 'linked', false),
  (2, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001', 2097, 5000, 'approved', 'linked', false),
  (3, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000004', 2097, 10000, 'approved', 'linked', false),
  (4, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001', 2097, 10000, 'approved', 'legacy_virtual', false),
  (5, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001', 2097, 10000, 'pending', 'linked', false),
  (6, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001', 2097, 10000, 'approved', 'linked', true),
  (7, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001', 2097, 10000, 'receipt_received', 'linked', false),
  (8, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001', 2096, 10000, 'approved', 'linked', false),
  (9, 'c5300000-0000-4000-8000-000000000003', 'c5000000-0000-4000-8000-000000000011', 2097, 10000, 'approved', 'linked', false),
  (10, 'c5300000-0000-4000-8000-000000000002', 'c5000000-0000-4000-8000-000000000001', 2097, 10000, 'approved', 'linked', false),
  (11, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001', 2097, 10000, 'paid', 'linked', false),
  (12, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001', 2097, 10000, 'approved', 'linked', false),
  (13, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001', 2097, 10000, 'approved', 'linked', false),
  (14, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001', 2097, 10000, 'approved', 'linked', false),
  (15, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001', 2097, 10000, 'approved', 'linked', false),
  (16, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001', 2097, 10000, 'approved', 'linked', false),
  (17, 'c5300000-0000-4000-8000-000000000002', 'c5000000-0000-4000-8000-000000000001', 2097, 10000, 'approved', 'linked', false),
  (18, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001', 2097, 10000, 'approved', 'linked', false),
  (19, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001', 2097, 10000, 'approved', 'linked', false),
  (20, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001', 2097, 10000, 'approved', 'linked', false),
  -- #215: terminal statuses stay closed to purchases (21 and 22 are inserted later).
  (23, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001', 2097, 10000, 'rejected', 'linked', false),
  (24, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001', 2097, 10000, 'application_rejected', 'linked', false),
  (25, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001', 2097, 10000, 'unexecuted', 'linked', false)
) AS v(n, grp, applicant, fy, requested, status, mode, locked);

-- Existing expenses (all in G, FY 2097, wallet 01 unless noted).
--  01 A pending with receipt   02 B approved by 会計   03 A rejected
--  04 A income                05 A pending no receipt 06 A pending FY 2096
--  07 A 'received' expense    08 A accepted without approver
--  09 grant income for item 12 (received)
--  12 A approved expense with receipt (#215: applicants cannot attach it)
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, transaction_kind, approval_status, created_by,
  approved_by, approved_at, receipt_url
) VALUES
  ('c5600000-0000-4000-8000-000000000001', '2097-05-01', -3000, 'E1', 'c5300000-0000-4000-8000-000000000001', 2097, 'c5700000-0000-4000-8000-000000000001', 'expense', 'pending', 'c5000000-0000-4000-8000-000000000001', NULL, NULL, 'c5000000-0000-4000-8000-000000000001/e1.jpg'),
  ('c5600000-0000-4000-8000-000000000002', '2097-05-02', -20000, 'E2', 'c5300000-0000-4000-8000-000000000001', 2097, 'c5700000-0000-4000-8000-000000000001', 'expense', 'approved', 'c5000000-0000-4000-8000-000000000004', 'c5000000-0000-4000-8000-000000000002', '2097-05-03', 'c5000000-0000-4000-8000-000000000004/e2.jpg'),
  ('c5600000-0000-4000-8000-000000000003', '2097-05-03', -3000, 'E3', 'c5300000-0000-4000-8000-000000000001', 2097, 'c5700000-0000-4000-8000-000000000001', 'expense', 'rejected', 'c5000000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000002', '2097-05-04', 'c5000000-0000-4000-8000-000000000001/e3.jpg'),
  ('c5600000-0000-4000-8000-000000000004', '2097-05-04', 3000, 'E4', 'c5300000-0000-4000-8000-000000000001', 2097, 'c5700000-0000-4000-8000-000000000001', 'income', 'pending', 'c5000000-0000-4000-8000-000000000001', NULL, NULL, 'c5000000-0000-4000-8000-000000000001/e4.jpg'),
  ('c5600000-0000-4000-8000-000000000005', '2097-05-05', -3000, 'E5', 'c5300000-0000-4000-8000-000000000001', 2097, 'c5700000-0000-4000-8000-000000000001', 'expense', 'pending', 'c5000000-0000-4000-8000-000000000001', NULL, NULL, NULL),
  ('c5600000-0000-4000-8000-000000000006', '2096-06-01', -3000, 'E6', 'c5300000-0000-4000-8000-000000000001', 2096, 'c5700000-0000-4000-8000-000000000001', 'expense', 'pending', 'c5000000-0000-4000-8000-000000000001', NULL, NULL, 'c5000000-0000-4000-8000-000000000001/e6.jpg'),
  ('c5600000-0000-4000-8000-000000000007', '2097-05-07', -3000, 'E7', 'c5300000-0000-4000-8000-000000000001', 2097, 'c5700000-0000-4000-8000-000000000001', 'expense', 'received', 'c5000000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000002', '2097-05-08', 'c5000000-0000-4000-8000-000000000001/e7.jpg'),
  ('c5600000-0000-4000-8000-000000000008', '2097-05-08', -3000, 'E8', 'c5300000-0000-4000-8000-000000000001', 2097, 'c5700000-0000-4000-8000-000000000001', 'expense', 'accepted', 'c5000000-0000-4000-8000-000000000001', NULL, NULL, 'c5000000-0000-4000-8000-000000000001/e8.jpg'),
  ('c5600000-0000-4000-8000-000000000012', '2097-05-12', -3000, 'E12 own approved', 'c5300000-0000-4000-8000-000000000001', 2097, 'c5700000-0000-4000-8000-000000000001', 'expense', 'approved', 'c5000000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000002', '2097-05-13', 'c5000000-0000-4000-8000-000000000001/e12.jpg'),
  ('c5600000-0000-4000-8000-000000000009', '2097-05-09', 5000, 'grant', 'c5300000-0000-4000-8000-000000000001', 2097, 'c5700000-0000-4000-8000-000000000001', 'income', 'received', 'c5000000-0000-4000-8000-000000000002', 'c5000000-0000-4000-8000-000000000003', '2097-05-10', NULL);
INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
VALUES ('c5500000-0000-4000-8000-000000000012', 'c5600000-0000-4000-8000-000000000009', 'grant', 5000, 'c5000000-0000-4000-8000-000000000002');

-- Deferred PR4 invariants fire at statement end for the rest of the test.
SET CONSTRAINTS ALL IMMEDIATE;

-- ---------------------------------------------------------------------------
-- A. Catalog: signatures, owner, definer, search path, ACLs, private objects
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE pr5_rpcs(sig text) ON COMMIT DROP;
INSERT INTO pr5_rpcs VALUES
  ('public.record_subsidy_purchase(uuid,jsonb,jsonb,jsonb)'),
  ('public.link_existing_subsidy_purchase(uuid,integer,jsonb,jsonb)'),
  ('public.update_linked_purchase(uuid,integer,jsonb,jsonb,jsonb,text)'),
  ('public.delete_linked_purchase(uuid,integer,jsonb,text)'),
  ('public.decide_linked_purchase(uuid,integer,text,uuid,jsonb,jsonb,text)');

SELECT is(
  (SELECT count(*) FROM pr5_rpcs AS r
   JOIN pg_catalog.pg_proc AS p ON p.oid = r.sig::regprocedure
   WHERE p.prosecdef AND p.proconfig @> ARRAY['search_path=""']
     AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
     AND p.prorettype = 'jsonb'::regtype
     AND p.pronargdefaults = 0),
  5::bigint, 'five purchase RPCs: definer, empty search path, postgres owner, jsonb, no defaults'
);
SELECT is(
  (SELECT count(*) FROM pg_catalog.pg_proc AS p JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname IN ('record_subsidy_purchase', 'link_existing_subsidy_purchase',
     'update_linked_purchase', 'delete_linked_purchase', 'decide_linked_purchase')),
  5::bigint, 'no overloaded public variants'
);
SELECT ok(
  (SELECT bool_and(
      has_function_privilege('authenticated', r.sig, 'EXECUTE')
      AND NOT has_function_privilege('anon', r.sig, 'EXECUTE')
      AND NOT has_function_privilege('service_role', r.sig, 'EXECUTE')
      AND NOT EXISTS (
        SELECT 1 FROM pg_catalog.aclexplode((SELECT p.proacl FROM pg_catalog.pg_proc AS p WHERE p.oid = r.sig::regprocedure)) AS acl
        WHERE acl.grantee = 0
      ))
   FROM pr5_rpcs AS r),
  'only authenticated can execute the purchase RPCs'
);
SELECT ok(
  NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc AS p JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
    WHERE n.nspname = 'private'
      AND (p.proname LIKE 'subsidy_purchase\_%' OR p.proname IN ('confirm_linked_item_receipt',
           'guard_and_bump_transaction_version', 'guard_subsidy_items_purchase_revision'))
      AND (has_function_privilege('authenticated', p.oid, 'EXECUTE')
        OR has_function_privilege('anon', p.oid, 'EXECUTE')
        OR has_function_privilege('service_role', p.oid, 'EXECUTE')
        OR pg_catalog.pg_get_userbyid(p.proowner) <> 'postgres')
  ),
  'private purchase helpers are owned by postgres and not executable by API roles'
);
SELECT ok(
  NOT has_table_privilege('authenticated', 'private.subsidy_purchase_requests', 'SELECT,INSERT,UPDATE,DELETE')
  AND NOT has_table_privilege('anon', 'private.subsidy_purchase_requests', 'SELECT,INSERT,UPDATE,DELETE')
  AND NOT has_table_privilege('service_role', 'private.subsidy_purchase_requests', 'SELECT,INSERT,UPDATE,DELETE')
  AND (SELECT pg_catalog.pg_get_userbyid(c.relowner) FROM pg_catalog.pg_class AS c
       WHERE c.oid = 'private.subsidy_purchase_requests'::regclass) = 'postgres',
  'idempotency records have no API privileges and are owned by postgres'
);
SELECT col_type_is('public', 'transactions', 'version', 'integer', 'transactions.version is integer');
SELECT col_default_is('public', 'transactions', 'version', '1', 'transactions.version defaults to 1');
SELECT col_default_is('public', 'transactions', 'subsidy_purchase_revision', '0', 'purchase revision defaults to 0');
SELECT col_default_is('public', 'subsidy_items', 'purchase_revision', '0', 'item purchase revision defaults to 0');
SELECT is((SELECT value FROM public.system_config WHERE key = 'subsidy_linked_ledger_enabled'), 'false',
  'migrations keep the linked ledger flag false');

-- #183: a JWT caller can attach a receipt path only when a real Storage object
-- exists, so every receipt path used by the cases below gets a matching object.
INSERT INTO storage.objects (bucket_id, name, owner, metadata) VALUES
  ('receipts', 'c5000000-0000-4000-8000-000000000001/e1.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/e10.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/e12.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/e3.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/e4.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/e6.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/e7.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/e8.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/r.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/r100.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/r110.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/r111.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/r112.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/r116.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/r117.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/r118.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/r120.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/r120b.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/r130.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/r140.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/r141.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/r142.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/r150.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/r151.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000001/r152.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000002/r110.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000002/r113.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000002/r114.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000003/r115.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000004/e2.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000004/r.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000004/x.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000009/r.jpg', NULL, '{"mimetype":"image/jpeg","size":1}'),
  ('receipts', 'c5000000-0000-4000-8000-000000000011/r160.jpg', NULL, '{"mimetype":"image/jpeg","size":1}');

-- ---------------------------------------------------------------------------
-- B. Versions on ordinary transaction writes (legacy app compatibility)
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
UPDATE public.transactions SET description = 'E1 edited' WHERE id = 'c5600000-0000-4000-8000-000000000001';
RESET ROLE;
SELECT is(pg_temp.txv('c5600000-0000-4000-8000-000000000001'), 2, 'owner content edit increments the version once');
CREATE TEMP TABLE pr5_audit_before ON COMMIT DROP AS
SELECT count(*) AS n FROM public.audit_logs WHERE record_id = 'c5600000-0000-4000-8000-000000000001';
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
UPDATE public.transactions SET description = 'E1 edited' WHERE id = 'c5600000-0000-4000-8000-000000000001';
RESET ROLE;
SELECT is(pg_temp.txv('c5600000-0000-4000-8000-000000000001'), 2, 'no-op update keeps the version');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE record_id = 'c5600000-0000-4000-8000-000000000001'),
  (SELECT n FROM pr5_audit_before), 'no-op update writes no audit row');
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
SELECT throws_ok($$UPDATE public.transactions SET version = 9 WHERE id = 'c5600000-0000-4000-8000-000000000001'$$,
  '42501', NULL, 'applicant cannot set the version');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000002');
SELECT throws_ok($$UPDATE public.transactions SET version = 9 WHERE id = 'c5600000-0000-4000-8000-000000000001'$$,
  '42501', 'transaction_version_managed_by_database', '会計 cannot set the version');
SELECT throws_ok($$UPDATE public.transactions SET subsidy_purchase_revision = 3 WHERE id = 'c5600000-0000-4000-8000-000000000001'$$,
  '42501', 'subsidy_purchase_rpc_required', '会計 cannot write the purchase revision');
SELECT throws_ok($$UPDATE public.subsidy_items SET purchase_revision = 1 WHERE id = 'c5500000-0000-4000-8000-000000000004'$$,
  '42501', 'subsidy_purchase_rpc_required', '会計 cannot write item purchase revisions directly');
RESET ROLE;
SELECT throws_ok($$UPDATE public.transactions SET version = 9 WHERE id = 'c5600000-0000-4000-8000-000000000001'$$,
  '42501', 'transaction_version_managed_by_database', 'trusted code cannot set the version either');
SELECT throws_ok($$INSERT INTO public.transactions (date, amount, description, accounting_group_id, fiscal_year_id,
    financial_account_id, transaction_kind, created_by, version)
  VALUES ('2097-05-01', -1, 'x', 'c5300000-0000-4000-8000-000000000001', 2097,
    'c5700000-0000-4000-8000-000000000001', 'expense', 'c5000000-0000-4000-8000-000000000001', 2)$$,
  '42501', 'transaction_version_managed_by_database', 'insert cannot choose a version');
SET LOCAL ROLE service_role;
SELECT throws_ok($$UPDATE public.transactions SET subsidy_purchase_revision = 3 WHERE id = 'c5600000-0000-4000-8000-000000000001'$$,
  '42501', 'subsidy_purchase_rpc_required', 'service_role cannot write the purchase revision');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- C. Authentication gate
-- ---------------------------------------------------------------------------
SET LOCAL ROLE anon;
SELECT throws_ok($$SELECT public.record_subsidy_purchase(gen_random_uuid(), '{}'::jsonb, '[]'::jsonb, '[]'::jsonb)$$,
  '42501', NULL, 'anon cannot execute');
RESET ROLE;
SET LOCAL ROLE service_role;
SELECT throws_ok($$SELECT public.decide_linked_purchase(gen_random_uuid(), 1, 'approve', NULL, '[]'::jsonb, '[]'::jsonb, NULL)$$,
  '42501', NULL, 'service_role cannot execute');
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{}', true);
SELECT throws_ok($$SELECT public.record_subsidy_purchase(gen_random_uuid(), '{}'::jsonb, '[]'::jsonb, '[]'::jsonb)$$,
  '42501', 'subsidy_auth_required', 'missing JWT subject is refused');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000007');
SELECT throws_ok($$SELECT public.delete_linked_purchase(gen_random_uuid(), 1, '[]'::jsonb, NULL)$$,
  '42501', 'subsidy_purchase_permission_denied', 'actor without profile is refused');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000008');
SELECT throws_ok($$SELECT public.decide_linked_purchase(gen_random_uuid(), 1, 'approve', NULL, '[]'::jsonb, '[]'::jsonb, NULL)$$,
  '42501', 'subsidy_purchase_permission_denied', 'deleted 会計 is refused');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000005');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase(gen_random_uuid(), 1, '[]'::jsonb, '[]'::jsonb)$$,
  '42501', 'subsidy_purchase_permission_denied', 'Tier 7 with 会計 is refused');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000006', '{"app_metadata":{"must_change_password":true}}');
SELECT throws_ok($$SELECT public.update_linked_purchase(gen_random_uuid(), 1, '{}'::jsonb, NULL, '[]'::jsonb, NULL)$$,
  '42501', 'subsidy_password_change_required', 'password-change-pending actor is refused');

-- ---------------------------------------------------------------------------
-- D. Feature flag false
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
SELECT throws_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000100',
    pg_temp.purchase('2097-06-01', 12000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r100.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 12000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000001'))$$,
  '42501', 'subsidy_linked_feature_disabled', 'flag false: purchase creation is refused');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000002');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase('c5600000-0000-4000-8000-000000000001', 2,
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 1000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000001'))$$,
  '42501', 'subsidy_linked_feature_disabled', 'flag false: attachment is refused');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.transactions WHERE id = 'c5600000-0000-4000-8000-000000000100'), 0::bigint,
  'refused creation left no transaction');

UPDATE public.system_config SET value = 'true' WHERE key = 'subsidy_linked_ledger_enabled';

-- ---------------------------------------------------------------------------
-- E. Payload validation (applicant A, item 01)
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
CREATE FUNCTION pg_temp.try_record(p_purchase jsonb, p_allocations jsonb, p_expected jsonb DEFAULT NULL)
RETURNS jsonb LANGUAGE sql AS $$
  SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000101', p_purchase, p_allocations,
    COALESCE(p_expected, pg_temp.exp('c5500000-0000-4000-8000-000000000001')));
$$;
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg') || '{"approval_status":"approved"}',
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 1000)))$$,
  '22023', 'subsidy_invalid_input', 'unknown purchase field (approval smuggling) is refused');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg') || '{"created_by":"c5000000-0000-4000-8000-000000000002"}',
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 1000)))$$,
  '22023', 'subsidy_invalid_input', 'creator field is refused');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg') - 'date',
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 1000)))$$,
  '22023', 'subsidy_invalid_input', 'missing date is refused');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-02-30', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 1000)))$$,
  '22023', 'subsidy_invalid_input', 'invalid calendar date is refused');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 0, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 1000)))$$,
  '22023', 'subsidy_invalid_input', 'zero amount is refused');
SELECT throws_ok($$SELECT pg_temp.try_record(jsonb_set(pg_temp.purchase('2097-06-01', 1, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'), '{amount}', '1000.5'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 1000)))$$,
  '22023', 'subsidy_invalid_input', 'fractional amount is refused');
SELECT throws_ok($$SELECT pg_temp.try_record(jsonb_set(pg_temp.purchase('2097-06-01', 1, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'), '{amount}', '2147483648'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 1000)))$$,
  '22023', 'subsidy_invalid_input', 'amount above int4 max is refused');
SELECT throws_ok($$SELECT pg_temp.try_record(jsonb_set(pg_temp.purchase('2097-06-01', 1, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'), '{amount}', '"1000"'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 1000)))$$,
  '22023', 'subsidy_invalid_input', 'string amount is refused');
SELECT throws_ok($$SELECT pg_temp.try_record(jsonb_set(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'), '{description}', '"   "'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 1000)))$$,
  '22023', 'subsidy_invalid_input', 'blank description is refused');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'x') - 'receipt_url',
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 1000)))$$,
  '22023', 'subsidy_receipt_required', 'missing receipt is refused');
SELECT throws_ok($$SELECT pg_temp.try_record(jsonb_set(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'x'), '{receipt_url}', 'null'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 1000)))$$,
  '22023', 'subsidy_receipt_required', 'null receipt is refused');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    '[]'::jsonb)$$,
  '22023', 'subsidy_invalid_input', 'empty allocation set is refused');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 500), pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 500)))$$,
  '22023', 'subsidy_invalid_input', 'duplicate allocation item is refused');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 500) || '{"ledger_mode":"linked"}'))$$,
  '22023', 'subsidy_invalid_input', 'unknown allocation field is refused');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 500) || '{"actual_quantity":1.2345}'))$$,
  '22023', 'subsidy_invalid_input', 'quantity with four decimals is refused, not rounded');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 500) || '{"actual_quantity":1000000000}'))$$,
  '22023', 'subsidy_invalid_input', 'quantity beyond numeric(12,3) is refused');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 500) || jsonb_build_object('purchase_note', repeat('x', 501))))$$,
  '22023', 'subsidy_invalid_input', 'over-long purchase note is refused');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(jsonb_build_object('subsidy_item_id', 'not-a-uuid', 'allocated_amount', 500)))$$,
  '22023', 'subsidy_invalid_input', 'malformed item id is refused');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 500)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000001') || pg_temp.exp('c5500000-0000-4000-8000-000000000001'))$$,
  '22023', 'subsidy_invalid_input', 'duplicate expected item is refused');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 500)),
    '[{"id":"c5500000-0000-4000-8000-000000000001","status":"approved","version":0}]')$$,
  '22023', 'subsidy_invalid_input', 'non-positive expected version is refused');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 500)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000001', 'c5500000-0000-4000-8000-000000000002'))$$,
  '55000', 'subsidy_purchase_conflict', 'extra expected item is a conflict');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 500)), '[]'::jsonb)$$,
  '55000', 'subsidy_purchase_conflict', 'missing expected item is a conflict');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 500)),
    '[{"id":"c5500000-0000-4000-8000-000000000001","status":"approved","version":7}]')$$,
  '55000', 'subsidy_status_conflict', 'stale expected item version is a conflict');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 500)),
    '[{"id":"c5500000-0000-4000-8000-000000000001","status":"pending","version":1}]')$$,
  '55000', 'subsidy_status_conflict', 'stale expected item status is a conflict');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2150-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 500)))$$,
  '22023', 'subsidy_purchase_fiscal_year_invalid', 'a date outside every fiscal year is refused');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000004/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 500)))$$,
  '42501', 'subsidy_receipt_path_denied', 'another user''s receipt path is refused');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/../x.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 500)))$$,
  '42501', 'subsidy_receipt_path_denied', 'path traversal receipt is refused');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg') || '{"financial_account_id":null}',
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 500)))$$,
  '42501', 'subsidy_wallet_permission_denied', 'applicant cannot send a wallet, even null');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg') || '{"financial_account_id":"c5700000-0000-4000-8000-000000000002"}',
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 500)))$$,
  '42501', 'subsidy_wallet_permission_denied', 'applicant cannot forge a wallet');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 1500)))$$,
  '22023', 'subsidy_purchase_allocation_exceeded', 'allocation above the receipt amount is refused');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000003', 500)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000003'))$$,
  '42501', 'subsidy_purchase_permission_denied', 'applicant cannot allocate to another applicant''s item');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000004', 500)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000004'))$$,
  '22023', 'subsidy_purchase_state_invalid', 'legacy item cannot receive purchases');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000023', 500)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000023'))$$,
  '22023', 'subsidy_purchase_state_invalid', 'terminal item (rejected) cannot receive purchases (#215 keeps this closed)');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000024', 500)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000024'))$$,
  '22023', 'subsidy_purchase_state_invalid', 'terminal item (application_rejected) cannot receive purchases (#215 keeps this closed)');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000025', 500)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000025'))$$,
  '22023', 'subsidy_purchase_state_invalid', 'terminal item (unexecuted) cannot receive purchases (#215 keeps this closed)');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000006', 500)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000006'))$$,
  '42501', 'subsidy_purchase_locked', 'filing-locked item is frozen');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000007', 500)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000007'))$$,
  '42501', 'subsidy_transition_consult_required', 'receipt_received item needs consultation');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000011', 500)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000011'))$$,
  '42501', 'subsidy_purchase_locked', 'paid item is frozen');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000012', 500)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000012'))$$,
  '42501', 'subsidy_purchase_locked', 'item with a received grant is frozen');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000008', 500)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000008'))$$,
  '42501', 'subsidy_past_year_denied', 'past-year item requires admin');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000002', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 500)))$$,
  '22023', 'subsidy_invalid_input', 'item and purchase groups must match');
SELECT throws_ok($$SELECT pg_temp.try_record(pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000003', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000009', 500)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000009'))$$,
  '42501', 'subsidy_group_filing_denied', 'filing into a team group requires membership');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000009');
SELECT throws_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000101',
    pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000009/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000009', 500)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000009'))$$,
  'P0002', 'subsidy_item_not_found', 'an unreadable item is reported as not found');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.transactions WHERE id = 'c5600000-0000-4000-8000-000000000101'), 0::bigint,
  'every refused creation rolled back the reserved transaction');
SELECT is(pg_temp.itemv('c5500000-0000-4000-8000-000000000001'), 1, 'refused creations did not bump the item');

-- ---------------------------------------------------------------------------
-- F. Successful creation, idempotent retries
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
CREATE TEMP TABLE pr5_result(label text PRIMARY KEY, body jsonb) ON COMMIT DROP;
GRANT ALL ON pr5_result TO authenticated;
-- ¥12,000 purchase against 算定額 ¥8,000 / requested ¥10,000 allocates ¥12,000.
INSERT INTO pr5_result SELECT 'create1', public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000110',
  pg_temp.purchase('2097-06-01', 12000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r110.jpg'),
  jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 12000) || '{"actual_quantity":2,"actual_unit_price":6000,"purchase_note":"測定器"}'),
  pg_temp.exp('c5500000-0000-4000-8000-000000000001'));
RESET ROLE;
SELECT is((SELECT body - 'items' FROM pr5_result WHERE label = 'create1'),
  jsonb_build_object('schema_version', 1, 'operation', 'record_subsidy_purchase',
    'transaction_id', 'c5600000-0000-4000-8000-000000000110', 'transaction_version', 1,
    'approval_status', 'pending', 'noop', false, 'replayed', false, 'old_receipt_url', NULL,
    'new_receipt_url', 'c5000000-0000-4000-8000-000000000001/r110.jpg'),
  'create returns the documented result shape');
SELECT is((SELECT body -> 'items' FROM pr5_result WHERE label = 'create1'),
  '[{"id":"c5500000-0000-4000-8000-000000000001","status":"approved","version":2}]'::jsonb,
  'create returns database item versions');
SELECT ok(EXISTS (
  SELECT 1 FROM public.transactions AS t
  WHERE t.id = 'c5600000-0000-4000-8000-000000000110' AND t.amount = -12000 AND t.approval_status = 'pending'
    AND t.created_by = 'c5000000-0000-4000-8000-000000000001' AND t.fiscal_year_id = 2097
    AND t.financial_account_id = 'c5700000-0000-4000-8000-000000000001' AND t.transaction_kind = 'expense'
    AND t.subsidy_item_id IS NULL AND t.approved_by IS NULL AND t.version = 1
    AND t.receipt_url = 'c5000000-0000-4000-8000-000000000001/r110.jpg'
), 'creation writes one negative pending expense with the default cash wallet');
SELECT ok(EXISTS (
  SELECT 1 FROM public.subsidy_item_links AS l
  WHERE l.transaction_id = 'c5600000-0000-4000-8000-000000000110' AND l.role = 'purchase'
    AND l.allocated_amount = 12000 AND l.actual_quantity = 2 AND l.actual_unit_price = 6000
    AND l.purchase_note = '測定器' AND l.created_by = 'c5000000-0000-4000-8000-000000000001'
), 'creation writes the allocation (above 算定額, no cap)');
SELECT is((SELECT purchase_revision FROM public.subsidy_items WHERE id = 'c5500000-0000-4000-8000-000000000001'), 1,
  'creation increments the item purchase revision once');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE source = 'db_rpc' AND record_id = 'c5600000-0000-4000-8000-000000000110'
  AND changed_by = 'c5000000-0000-4000-8000-000000000001' AND new_data -> '_rpc' ->> 'name' = 'record_subsidy_purchase'), 1::bigint,
  'creation writes one semantic audit event');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE source = 'db_trigger' AND table_name = 'subsidy_item_links'
  AND new_data ->> 'transaction_id' = 'c5600000-0000-4000-8000-000000000110'), 1::bigint,
  'trusted row audit records the link');
SELECT ok(EXISTS (SELECT 1 FROM private.subsidy_purchase_requests AS r
  WHERE r.transaction_id = 'c5600000-0000-4000-8000-000000000110'
    AND r.actor_id = 'c5000000-0000-4000-8000-000000000001'
    AND r.request_payload -> 'purchase' ->> 'receipt_url' = 'c5000000-0000-4000-8000-000000000001/r110.jpg'
    AND NOT r.request_payload ? 'expected_items'),
  'idempotency record keeps the normalized request without expectations');

SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
-- Lost response: same UUID, same payload, original (now stale) expectations.
INSERT INTO pr5_result SELECT 'replay1', public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000110',
  pg_temp.purchase('2097-06-01', 12000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r110.jpg'),
  jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 12000) || '{"actual_quantity":2.000,"actual_unit_price":6000,"purchase_note":"測定器"}'),
  '[{"id":"c5500000-0000-4000-8000-000000000001","status":"approved","version":1}]');
SELECT throws_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000110',
    pg_temp.purchase('2097-06-01', 12001, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r110.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 12000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000001'))$$,
  '55000', 'subsidy_purchase_idempotency_conflict', 'same UUID with a changed payload conflicts');
SELECT throws_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000001',
    pg_temp.purchase('2097-06-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 500)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000001'))$$,
  '55000', 'subsidy_purchase_idempotency_conflict', 'UUID of an unrelated transaction conflicts');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000002');
SELECT throws_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000110',
    pg_temp.purchase('2097-06-01', 12000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000002/r110.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 12000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000001'))$$,
  '55000', 'subsidy_purchase_idempotency_conflict', 'same UUID from a different actor conflicts');
RESET ROLE;
SELECT is((SELECT body FROM pr5_result WHERE label = 'replay1'),
  (SELECT body || '{"replayed":true}' FROM pr5_result WHERE label = 'create1'),
  'same UUID and payload replays the saved result even with stale expectations');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE source = 'db_rpc' AND record_id = 'c5600000-0000-4000-8000-000000000110'), 1::bigint,
  'replay and conflicts write no audit');
SELECT is(pg_temp.itemv('c5500000-0000-4000-8000-000000000001'), 2, 'replay mutates nothing');

-- Mixed receipt (¥15,000 with ¥12,000 subsidy goods) across two items, and a
-- past-date purchase by an applicant into a current item.
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
SELECT lives_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000111',
    pg_temp.purchase('2097-06-02', 15000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r111.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000002', 4000), pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 8000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000001', 'c5500000-0000-4000-8000-000000000002'))$$,
  'one receipt allocates to two items and leaves a club-fee remainder');
SELECT lives_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000112',
    pg_temp.purchase('2096-12-01', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r112.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000016', 1000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000016'))$$,
  'historical creation into a current item uses the default cash wallet');
RESET ROLE;
SELECT is((SELECT fiscal_year_id FROM public.transactions WHERE id = 'c5600000-0000-4000-8000-000000000112'), 2096,
  'fiscal year is derived from the purchase date (cross-FY link allowed)');
SELECT is((SELECT sum(l.allocated_amount)::integer FROM public.subsidy_item_links AS l
  JOIN public.transactions AS t ON t.id = l.transaction_id
  WHERE l.subsidy_item_id = 'c5500000-0000-4000-8000-000000000001' AND t.deleted_at IS NULL), 20000,
  'multiple receipts allocate to one item without a cap');
SELECT is(ARRAY(SELECT version FROM public.subsidy_items WHERE id IN ('c5500000-0000-4000-8000-000000000001', 'c5500000-0000-4000-8000-000000000002') ORDER BY id),
  ARRAY[3, 2], 'only the allocated items were bumped, each once');

-- Accounting records for another applicant (creator is the actor) with a
-- non-default active wallet; inactive / past-year wallet rules.
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000002');
SELECT lives_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000113',
    pg_temp.purchase('2097-06-03', 3000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000002/r113.jpg')
      || '{"financial_account_id":"c5700000-0000-4000-8000-000000000002"}',
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000003', 3000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000003'))$$,
  '会計 records a purchase for another applicant with a selected wallet');
SELECT throws_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000114',
    pg_temp.purchase('2097-06-03', 3000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000002/r114.jpg')
      || '{"financial_account_id":"c5700000-0000-4000-8000-000000000003"}',
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000003', 3000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000003'))$$,
  '22023', 'subsidy_wallet_invalid', 'inactive wallet is refused');
SELECT throws_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000114',
    pg_temp.purchase('2096-06-03', 3000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000002/r114.jpg')
      || '{"financial_account_id":"c5700000-0000-4000-8000-000000000002"}',
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000003', 3000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000003'))$$,
  '42501', 'subsidy_wallet_permission_denied', '会計 cannot assign a non-default wallet in a past year');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000003');
SELECT lives_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000115',
    pg_temp.purchase('2096-06-03', 3000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000003/r115.jpg')
      || '{"financial_account_id":"c5700000-0000-4000-8000-000000000002"}',
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000008', 3000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000008'))$$,
  'admin may use a historical wallet and a past-year item');
RESET ROLE;
SELECT is((SELECT created_by FROM public.transactions WHERE id = 'c5600000-0000-4000-8000-000000000113'),
  'c5000000-0000-4000-8000-000000000002'::uuid, '会計 is the creator, not the item applicant');

-- Forced audit failure rolls back the transaction, links, revisions and the
-- idempotency record; a retry then succeeds once.
CREATE FUNCTION pg_temp.fail_purchase_audit() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.source = 'db_rpc' AND NEW.new_data -> '_rpc' ->> 'name' = 'record_subsidy_purchase' THEN
    RAISE EXCEPTION 'forced audit failure';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER pr5_fail_audit BEFORE INSERT ON public.audit_logs
  FOR EACH ROW EXECUTE FUNCTION pg_temp.fail_purchase_audit();
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
SELECT throws_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000116',
    pg_temp.purchase('2097-06-04', 2000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r116.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000018', 2000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000018'))$$,
  'P0001', 'forced audit failure', 'audit failure aborts the RPC');
RESET ROLE;
DROP TRIGGER pr5_fail_audit ON public.audit_logs;
SELECT ok(
  NOT EXISTS (SELECT 1 FROM public.transactions WHERE id = 'c5600000-0000-4000-8000-000000000116')
  AND NOT EXISTS (SELECT 1 FROM public.subsidy_item_links WHERE transaction_id = 'c5600000-0000-4000-8000-000000000116')
  AND NOT EXISTS (SELECT 1 FROM private.subsidy_purchase_requests WHERE transaction_id = 'c5600000-0000-4000-8000-000000000116')
  AND (SELECT purchase_revision FROM public.subsidy_items WHERE id = 'c5500000-0000-4000-8000-000000000018') = 0,
  'audit failure leaves no transaction, link, revision or idempotency record');
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
SELECT is((public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000116',
    pg_temp.purchase('2097-06-04', 2000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r116.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000018', 2000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000018')) ->> 'replayed'), 'false',
  'client retry after the failure creates the purchase once');
RESET ROLE;

-- Replay reauthorizes every item the saved result names: once item 21 is
-- deleted, the creator's retry no longer reveals it.
INSERT INTO public.subsidy_items (
  id, category, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, approved_amount, justification, status, ledger_mode
) VALUES ('c5500000-0000-4000-8000-000000000021', 'activity', 'equipment',
  'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001', 2097,
  'PR5 item 21', 10000, 8000, 'r', 'approved', 'linked');
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
SELECT lives_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000118',
    pg_temp.purchase('2097-06-05', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r118.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000021', 1000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000021'))$$, 'fixture purchase 118 on item 21');
RESET ROLE;
UPDATE public.subsidy_items SET deleted_at = now() WHERE id = 'c5500000-0000-4000-8000-000000000021';
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
SELECT throws_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000118',
    pg_temp.purchase('2097-06-05', 1000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r118.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000021', 1000)),
    '[{"id":"c5500000-0000-4000-8000-000000000021","status":"approved","version":1}]')$$,
  'P0002', 'subsidy_item_not_found', 'replay refuses to reveal an item the actor can no longer read');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- G. link_existing_subsidy_purchase
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
-- #215: an applicant may attach their own pending expense (asserted in
-- subsidy_issue215_pre_approval_links.test.sql); every other expense shape
-- stays denied: another member's, and a confirmed one of their own.
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase('c5600000-0000-4000-8000-000000000002', 1,
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000015', 1000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000015'))$$,
  '42501', 'subsidy_purchase_permission_denied', 'applicants cannot attach another member''s expense');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase('c5600000-0000-4000-8000-000000000012', 1,
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000015', 1000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000015'))$$,
  '42501', 'subsidy_purchase_permission_denied', 'applicants cannot attach their own confirmed expense');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000002');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase('c5600000-0000-4000-8000-000000000001', 1,
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000015', 1000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000015'))$$,
  '55000', 'subsidy_purchase_conflict', 'stale transaction version conflicts');
INSERT INTO pr5_result SELECT 'link1', public.link_existing_subsidy_purchase('c5600000-0000-4000-8000-000000000001', 2,
  jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000015', 2000)),
  pg_temp.exp('c5500000-0000-4000-8000-000000000015'));
INSERT INTO pr5_result SELECT 'link1-noop', public.link_existing_subsidy_purchase('c5600000-0000-4000-8000-000000000001', 3,
  jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000015', 2000)),
  pg_temp.exp('c5500000-0000-4000-8000-000000000015'));
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase('c5600000-0000-4000-8000-000000000001', 2,
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000015', 2000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000015'))$$,
  '55000', 'subsidy_purchase_conflict', 'repeating an old successful attachment conflicts');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase('c5600000-0000-4000-8000-000000000001', 3,
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000015', 2000), pg_temp.alloc('c5500000-0000-4000-8000-000000000019', 1001)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000015', 'c5500000-0000-4000-8000-000000000019'))$$,
  '22023', 'subsidy_purchase_allocation_exceeded', 'attachment cannot over-allocate the receipt');
SELECT lives_ok($$SELECT public.link_existing_subsidy_purchase('c5600000-0000-4000-8000-000000000002', 1,
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000003', 15000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000003'))$$,
  'a confirmed expense can be attached');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase('c5600000-0000-4000-8000-000000000003', 1,
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000015', 100)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000015'))$$,
  '22023', 'subsidy_purchase_state_invalid', 'a rejected expense cannot be attached');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase('c5600000-0000-4000-8000-000000000004', 1,
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000015', 100)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000015'))$$,
  '22023', 'subsidy_purchase_state_invalid', 'income cannot be attached as a purchase');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase('c5600000-0000-4000-8000-000000000005', 1,
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000015', 100)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000015'))$$,
  '22023', 'subsidy_receipt_required', 'an expense without receipt cannot be attached');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase('c5600000-0000-4000-8000-000000000007', 1,
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000015', 100)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000015'))$$,
  '22023', 'subsidy_purchase_state_invalid', 'income-only received status is not a confirmed expense');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase('c5600000-0000-4000-8000-000000000008', 1,
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000015', 100)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000015'))$$,
  '22023', 'subsidy_purchase_state_invalid', 'legacy accepted without approver is not attachable');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase('c5600000-0000-4000-8000-000000000006', 1,
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000015', 100)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000015'))$$,
  '42501', 'subsidy_past_year_denied', 'attaching a past-year expense requires admin');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase(gen_random_uuid(), 1,
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000015', 100)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000015'))$$,
  'P0002', 'subsidy_purchase_not_found', 'missing expense is not found');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000003');
SELECT lives_ok($$SELECT public.link_existing_subsidy_purchase('c5600000-0000-4000-8000-000000000006', 1,
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000015', 100)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000015'))$$,
  'admin attaches a past-year expense');
RESET ROLE;
SELECT is((SELECT body ->> 'transaction_version' FROM pr5_result WHERE label = 'link1'), '3',
  'attachment bumps the transaction version exactly once');
SELECT ok((SELECT (body ->> 'noop')::boolean AND (body ->> 'transaction_version') = '3' FROM pr5_result WHERE label = 'link1-noop'),
  'identical attachment with current expectations is a no-op');
SELECT ok(EXISTS (SELECT 1 FROM public.transactions WHERE id = 'c5600000-0000-4000-8000-000000000001'
  AND approval_status = 'pending' AND created_by = 'c5000000-0000-4000-8000-000000000001'
  AND subsidy_purchase_revision = 1 AND description = 'E1 edited'),
  'attachment preserves content, creator and status');
SELECT ok(EXISTS (SELECT 1 FROM public.transactions WHERE id = 'c5600000-0000-4000-8000-000000000002'
  AND approval_status = 'approved' AND approved_by = 'c5000000-0000-4000-8000-000000000002'
  AND approved_at = '2097-05-03'),
  'attachment of a confirmed expense preserves its approval');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE source = 'db_rpc' AND record_id = 'c5600000-0000-4000-8000-000000000001'), 1::bigint,
  'one semantic audit for the attachment, none for the no-op');

-- Q1=A: a refunded expense may be attached once; afterwards its allocations
-- are not changed in place (identical requests remain no-ops).
-- #183: fixtures are written as the migration owner, so drop the end-user claims
-- left by the previous act(); the receipt guard exempts writers without a user.
SELECT set_config('request.jwt.claims', '', true);
INSERT INTO public.subsidy_items (
  id, category, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, approved_amount, justification, status, ledger_mode
) VALUES ('c5500000-0000-4000-8000-000000000022', 'activity', 'equipment',
  'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001', 2097,
  'PR5 item 22', 10000, 8000, 'r', 'approved', 'linked');
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, transaction_kind, approval_status, created_by,
  approved_by, approved_at, receipt_url
) VALUES ('c5600000-0000-4000-8000-000000000010', '2097-05-10', -6000, 'E10 refunded',
  'c5300000-0000-4000-8000-000000000001', 2097, 'c5700000-0000-4000-8000-000000000001', 'expense',
  'refunded', 'c5000000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000002', '2097-05-11',
  'c5000000-0000-4000-8000-000000000001/e10.jpg');
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000002');
SELECT lives_ok($$SELECT public.link_existing_subsidy_purchase('c5600000-0000-4000-8000-000000000010', 1,
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000022', 5000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000022'))$$,
  'a refunded expense can be attached once');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase('c5600000-0000-4000-8000-000000000010', 2,
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000022', 4000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000022'))$$,
  '42501', 'subsidy_transition_consult_required', 'allocations of a linked refunded purchase cannot be changed');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase('c5600000-0000-4000-8000-000000000010', 2,
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000022', 5000) || '{"purchase_note":"x"}'),
    pg_temp.exp('c5500000-0000-4000-8000-000000000022'))$$,
  '42501', 'subsidy_transition_consult_required', 'details of a linked refunded purchase cannot be changed');
SELECT throws_ok($$SELECT public.link_existing_subsidy_purchase('c5600000-0000-4000-8000-000000000010', 2,
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000019', 5000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000019', 'c5500000-0000-4000-8000-000000000022'))$$,
  '42501', 'subsidy_transition_consult_required', 'a linked refunded purchase cannot be moved to another item');
SELECT ok((public.link_existing_subsidy_purchase('c5600000-0000-4000-8000-000000000010', 2,
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000022', 5000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000022')) ->> 'noop')::boolean,
  'an identical request on a linked refunded purchase is a no-op');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- H. update_linked_purchase
-- ---------------------------------------------------------------------------
-- Purchase 120: A, pending, ¥5,000 on item 15 (+ item 20 later).
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
SELECT lives_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000120',
    pg_temp.purchase('2097-07-01', 5000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r120.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000015', 4000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000015'))$$, 'fixture purchase 120');
SELECT throws_ok($$SELECT public.update_linked_purchase('c5600000-0000-4000-8000-000000000120', 1,
    '{"approval_status":"approved"}', NULL, pg_temp.exp('c5500000-0000-4000-8000-000000000015'), NULL)$$,
  '22023', 'subsidy_invalid_input', 'approval fields cannot be smuggled into changes');
SELECT throws_ok($$SELECT public.update_linked_purchase('c5600000-0000-4000-8000-000000000120', 1,
    '{"accounting_group_id":"c5300000-0000-4000-8000-000000000002"}', NULL, pg_temp.exp('c5500000-0000-4000-8000-000000000015'), NULL)$$,
  '22023', 'subsidy_invalid_input', 'group reassignment is refused');
SELECT throws_ok($$SELECT public.update_linked_purchase('c5600000-0000-4000-8000-000000000120', 1,
    '{}', '[]', pg_temp.exp('c5500000-0000-4000-8000-000000000015'), NULL)$$,
  '22023', 'subsidy_invalid_input', 'unlink-all is not an operation');
SELECT throws_ok($$SELECT public.update_linked_purchase('c5600000-0000-4000-8000-000000000120', 1,
    '{"receipt_url":null}', NULL, pg_temp.exp('c5500000-0000-4000-8000-000000000015'), NULL)$$,
  '22023', 'subsidy_receipt_required', 'the receipt cannot be cleared');
SELECT throws_ok($$SELECT public.update_linked_purchase('c5600000-0000-4000-8000-000000000120', 1,
    '{"financial_account_id":"c5700000-0000-4000-8000-000000000002"}', NULL, pg_temp.exp('c5500000-0000-4000-8000-000000000015'), NULL)$$,
  '42501', 'subsidy_wallet_permission_denied', 'applicant cannot change the wallet');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000002');
SELECT throws_ok($$SELECT public.update_linked_purchase('c5600000-0000-4000-8000-000000000120', 1,
    '{"financial_account_id":null}', NULL, pg_temp.exp('c5500000-0000-4000-8000-000000000015'), NULL)$$,
  '22023', 'subsidy_invalid_input', 'an explicit null wallet is refused on update');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
SELECT throws_ok($$SELECT public.update_linked_purchase('c5600000-0000-4000-8000-000000000120', 1,
    '{"amount":3000}', NULL, pg_temp.exp('c5500000-0000-4000-8000-000000000015'), NULL)$$,
  '22023', 'subsidy_purchase_allocation_exceeded', 'amount reduction below the allocation is refused');
SELECT throws_ok($$SELECT public.update_linked_purchase('c5600000-0000-4000-8000-000000000120', 1,
    '{"receipt_url":"c5000000-0000-4000-8000-000000000004/x.jpg"}', NULL, pg_temp.exp('c5500000-0000-4000-8000-000000000015'), NULL)$$,
  '42501', 'subsidy_receipt_path_denied', 'replacement receipt must belong to the actor');
SELECT throws_ok($$SELECT public.update_linked_purchase('c5600000-0000-4000-8000-000000000120', 1,
    '{}', jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000003', 100)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000003', 'c5500000-0000-4000-8000-000000000015'), NULL)$$,
  '42501', 'subsidy_purchase_permission_denied', 'applicant cannot move allocations to another applicant''s item');
SELECT throws_ok($$SELECT public.update_linked_purchase('c5600000-0000-4000-8000-000000000120', 1,
    '{}', jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000015', 4000), pg_temp.alloc('c5500000-0000-4000-8000-000000000020', 500)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000015'), NULL)$$,
  '55000', 'subsidy_purchase_conflict', 'expectations must cover old and new items');
INSERT INTO pr5_result SELECT 'upd-noop', public.update_linked_purchase('c5600000-0000-4000-8000-000000000120', 1,
  '{"description":"[支援金] テスト"}', NULL, pg_temp.exp('c5500000-0000-4000-8000-000000000015'), NULL);
INSERT INTO pr5_result SELECT 'upd-content', public.update_linked_purchase('c5600000-0000-4000-8000-000000000120', 1,
  '{"description":"[支援金] 測定器 (修正)","receipt_url":"c5000000-0000-4000-8000-000000000001/r120b.jpg"}', NULL,
  pg_temp.exp('c5500000-0000-4000-8000-000000000015'), NULL);
RESET ROLE;
SELECT ok((SELECT (body ->> 'noop')::boolean AND (body ->> 'transaction_version') = '1' FROM pr5_result WHERE label = 'upd-noop'),
  'identical update with current expectations is a no-op');
SELECT ok((SELECT body ->> 'transaction_version' = '2'
    AND body ->> 'old_receipt_url' = 'c5000000-0000-4000-8000-000000000001/r120.jpg'
    AND body ->> 'new_receipt_url' = 'c5000000-0000-4000-8000-000000000001/r120b.jpg'
    AND body ->> 'approval_status' = 'pending'
  FROM pr5_result WHERE label = 'upd-content'),
  'owner pending edit bumps once and reports old/new receipt paths');
SELECT is(pg_temp.itemv('c5500000-0000-4000-8000-000000000015'), 5,
  'content edit bumps the linked item once (two attachments, create, edit)');

-- Allocation-only change: exactly one transaction version bump.
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
INSERT INTO pr5_result SELECT 'upd-alloc', public.update_linked_purchase('c5600000-0000-4000-8000-000000000120', 2,
  '{}', jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000020', 1000), pg_temp.alloc('c5500000-0000-4000-8000-000000000015', 4000)),
  pg_temp.exp('c5500000-0000-4000-8000-000000000015', 'c5500000-0000-4000-8000-000000000020'), NULL);
RESET ROLE;
SELECT ok(EXISTS (SELECT 1 FROM public.transactions WHERE id = 'c5600000-0000-4000-8000-000000000120'
  AND version = 3 AND subsidy_purchase_revision = 1), 'allocation-only change bumps revision and version once');
SELECT is(ARRAY[pg_temp.itemv('c5500000-0000-4000-8000-000000000015'), pg_temp.itemv('c5500000-0000-4000-8000-000000000020')],
  ARRAY[5, 2], 'only the changed pair (new item 20) is bumped; unchanged item 15 is not');

-- Flag false: maintenance of existing links works; a new pair is refused.
UPDATE public.system_config SET value = 'false' WHERE key = 'subsidy_linked_ledger_enabled';
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
SELECT lives_ok($$SELECT public.update_linked_purchase('c5600000-0000-4000-8000-000000000120', 3,
    '{"remarks":"flag off maintenance"}', jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000020', 900), pg_temp.alloc('c5500000-0000-4000-8000-000000000015', 4000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000015', 'c5500000-0000-4000-8000-000000000020'), NULL)$$,
  'flag false: existing pairs remain maintainable');
SELECT throws_ok($$SELECT public.update_linked_purchase('c5600000-0000-4000-8000-000000000120', 4,
    '{}', jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000020', 900), pg_temp.alloc('c5500000-0000-4000-8000-000000000015', 4000), pg_temp.alloc('c5500000-0000-4000-8000-000000000019', 1)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000015', 'c5500000-0000-4000-8000-000000000019', 'c5500000-0000-4000-8000-000000000020'), NULL)$$,
  '42501', 'subsidy_linked_feature_disabled', 'flag false: a new item pair is refused');
RESET ROLE;
UPDATE public.system_config SET value = 'true' WHERE key = 'subsidy_linked_ledger_enabled';

-- Confirmed edit by 会計 requires a reason and resets approval.
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000010');
SELECT lives_ok($$SELECT public.decide_linked_purchase('c5600000-0000-4000-8000-000000000120', 4, 'approve', NULL, '[]',
    pg_temp.exp('c5500000-0000-4000-8000-000000000015', 'c5500000-0000-4000-8000-000000000020'), NULL)$$,
  'second 会計 approves purchase 120');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
SELECT throws_ok($$SELECT public.update_linked_purchase('c5600000-0000-4000-8000-000000000120', 5,
    '{"remarks":"owner edit after approval"}', NULL, pg_temp.exp('c5500000-0000-4000-8000-000000000015', 'c5500000-0000-4000-8000-000000000020'), NULL)$$,
  '42501', 'subsidy_purchase_permission_denied', 'owner cannot edit a confirmed purchase');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000002');
SELECT throws_ok($$SELECT public.update_linked_purchase('c5600000-0000-4000-8000-000000000120', 5,
    '{"amount":6000}', NULL, pg_temp.exp('c5500000-0000-4000-8000-000000000015', 'c5500000-0000-4000-8000-000000000020'), NULL)$$,
  '22023', 'subsidy_reason_required', 'confirmed edit requires a reason');
SELECT throws_ok($$SELECT public.update_linked_purchase('c5600000-0000-4000-8000-000000000120', 5,
    '{"date":"2096-12-01"}', NULL, pg_temp.exp('c5500000-0000-4000-8000-000000000015', 'c5500000-0000-4000-8000-000000000020'), '過年度へ')$$,
  '42501', 'subsidy_past_year_denied', '会計 cannot move a purchase into a past year');
SELECT throws_ok($$SELECT public.update_linked_purchase('c5600000-0000-4000-8000-000000000120', 5,
    '{"financial_account_id":"c5700000-0000-4000-8000-000000000003"}', NULL, pg_temp.exp('c5500000-0000-4000-8000-000000000015', 'c5500000-0000-4000-8000-000000000020'), '財布')$$,
  '22023', 'subsidy_wallet_invalid', 'wallet correction must target an active wallet');
INSERT INTO pr5_result SELECT 'upd-reset', public.update_linked_purchase('c5600000-0000-4000-8000-000000000120', 5,
  '{"amount":6000,"financial_account_id":"c5700000-0000-4000-8000-000000000002"}', NULL,
  pg_temp.exp('c5500000-0000-4000-8000-000000000015', 'c5500000-0000-4000-8000-000000000020'), '金額訂正');
RESET ROLE;
SELECT ok(EXISTS (SELECT 1 FROM public.transactions WHERE id = 'c5600000-0000-4000-8000-000000000120'
  AND approval_status = 'pending' AND approved_by IS NULL AND approved_at IS NULL AND rejected_reason IS NULL
  AND amount = -6000 AND financial_account_id = 'c5700000-0000-4000-8000-000000000002' AND version = 6),
  'confirmed edit resets to pending with one version bump');
SELECT ok(EXISTS (SELECT 1 FROM public.audit_logs WHERE source = 'db_rpc' AND record_id = 'c5600000-0000-4000-8000-000000000120'
  AND new_data -> '_rpc' ->> 'name' = 'update_linked_purchase' AND new_data -> '_rpc' ->> 'reason' = '金額訂正'
  AND (new_data -> '_rpc' ->> 'reapproval_required')::boolean),
  'reapproval reset is audited with its reason');

-- Strictest item state across the purchase.
UPDATE public.subsidy_items SET status = 'receipt_received' WHERE id = 'c5500000-0000-4000-8000-000000000020';
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000002');
SELECT throws_ok($$SELECT public.update_linked_purchase('c5600000-0000-4000-8000-000000000120', 6,
    '{"remarks":"x"}', NULL, pg_temp.exp('c5500000-0000-4000-8000-000000000015', 'c5500000-0000-4000-8000-000000000020'), NULL)$$,
  '42501', 'subsidy_transition_consult_required', 'receipt_received item blocks edits');
SELECT throws_ok($$SELECT public.delete_linked_purchase('c5600000-0000-4000-8000-000000000120', 6,
    pg_temp.exp('c5500000-0000-4000-8000-000000000015', 'c5500000-0000-4000-8000-000000000020'), NULL)$$,
  '42501', 'subsidy_transition_consult_required', 'receipt_received item blocks deletion');
RESET ROLE;
UPDATE public.subsidy_items SET status = 'approved', filing_locked = true WHERE id = 'c5500000-0000-4000-8000-000000000020';
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000002');
SELECT throws_ok($$SELECT public.update_linked_purchase('c5600000-0000-4000-8000-000000000120', 6,
    '{"remarks":"x"}', NULL, pg_temp.exp('c5500000-0000-4000-8000-000000000015', 'c5500000-0000-4000-8000-000000000020'), NULL)$$,
  '42501', 'subsidy_purchase_locked', 'filing lock freezes content');
SELECT throws_ok($$SELECT public.delete_linked_purchase('c5600000-0000-4000-8000-000000000120', 6,
    pg_temp.exp('c5500000-0000-4000-8000-000000000015', 'c5500000-0000-4000-8000-000000000020'), NULL)$$,
  '42501', 'subsidy_purchase_locked', 'filing lock freezes deletion');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- I. delete_linked_purchase and totals
-- ---------------------------------------------------------------------------
-- Purchase 130 by A in G2 on items 10 + 17 (one transaction, two links).
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
SELECT lives_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000130',
    pg_temp.purchase('2097-07-02', 7000, 'c5300000-0000-4000-8000-000000000002', 'c5000000-0000-4000-8000-000000000001/r130.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000010', 3000), pg_temp.alloc('c5500000-0000-4000-8000-000000000017', 4000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000010', 'c5500000-0000-4000-8000-000000000017'))$$, 'fixture purchase 130');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000002');
SELECT is((SELECT pending FROM public.get_budget_usage(2097) WHERE accounting_group_id = 'c5300000-0000-4000-8000-000000000002'),
  7000::numeric, 'budget counts a multi-item purchase once');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000004');
SELECT throws_ok($$SELECT public.delete_linked_purchase('c5600000-0000-4000-8000-000000000130', 1,
    pg_temp.exp('c5500000-0000-4000-8000-000000000010', 'c5500000-0000-4000-8000-000000000017'), NULL)$$,
  '42501', 'subsidy_purchase_permission_denied', 'only the owner (or 会計/admin) deletes');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
SELECT lives_ok($$SELECT public.delete_linked_purchase('c5600000-0000-4000-8000-000000000130', 1,
    pg_temp.exp('c5500000-0000-4000-8000-000000000010', 'c5500000-0000-4000-8000-000000000017'), NULL)$$,
  'owner deletes their own pending purchase');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000002');
SELECT is(COALESCE((SELECT pending FROM public.get_budget_usage(2097) WHERE accounting_group_id = 'c5300000-0000-4000-8000-000000000002'), 0),
  0::numeric, 'deleted purchase leaves the budget totals');
RESET ROLE;
SELECT ok(EXISTS (SELECT 1 FROM public.transactions WHERE id = 'c5600000-0000-4000-8000-000000000130'
  AND deleted_at IS NOT NULL AND receipt_url = 'c5000000-0000-4000-8000-000000000001/r130.jpg' AND version = 2),
  'soft delete keeps the receipt reference');
SELECT is((SELECT count(*) FROM public.subsidy_item_links WHERE transaction_id = 'c5600000-0000-4000-8000-000000000130'), 2::bigint,
  'soft delete preserves the links as history');
SELECT is(ARRAY[pg_temp.itemv('c5500000-0000-4000-8000-000000000010'), pg_temp.itemv('c5500000-0000-4000-8000-000000000017')],
  ARRAY[3, 3], 'deletion bumps each linked item once');

-- Visibility: a team-group purchase is not found by an outsider; the team
-- member and 会計 can operate on it.
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000011');
SELECT lives_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000160',
    pg_temp.purchase('2097-07-03', 2000, 'c5300000-0000-4000-8000-000000000003', 'c5000000-0000-4000-8000-000000000011/r160.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000009', 2000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000009'))$$, 'team member records a team purchase');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000009');
SELECT throws_ok($$SELECT public.update_linked_purchase('c5600000-0000-4000-8000-000000000160', 1,
    '{"remarks":"x"}', NULL, '[{"id":"c5500000-0000-4000-8000-000000000009","status":"approved","version":2}]', NULL)$$,
  'P0002', 'subsidy_purchase_not_found', 'outsider: unreadable purchase is not found (update)');
SELECT throws_ok($$SELECT public.delete_linked_purchase('c5600000-0000-4000-8000-000000000160', 1,
    '[{"id":"c5500000-0000-4000-8000-000000000009","status":"approved","version":2}]', NULL)$$,
  'P0002', 'subsidy_purchase_not_found', 'outsider: unreadable purchase is not found (delete)');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000004');
SELECT throws_ok($$SELECT public.update_linked_purchase('c5600000-0000-4000-8000-000000000160', 1,
    '{"remarks":"x"}', NULL, '[{"id":"c5500000-0000-4000-8000-000000000009","status":"approved","version":2}]', NULL)$$,
  'P0002', 'subsidy_purchase_not_found', 'another applicant does not see a team purchase');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000002');
SELECT lives_ok($$SELECT public.decide_linked_purchase('c5600000-0000-4000-8000-000000000160', 1, 'approve', NULL, '[]',
    pg_temp.exp('c5500000-0000-4000-8000-000000000009'), NULL)$$,
  '会計 decides a team purchase');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- J. decide_linked_purchase and combined receipt confirmation
-- ---------------------------------------------------------------------------
-- Purchase 110 (A, ¥12,000 on item 01) and 111 (A, items 01+02).
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
SELECT throws_ok($$SELECT public.decide_linked_purchase('c5600000-0000-4000-8000-000000000110', 1, 'approve', NULL, '[]',
    pg_temp.exp('c5500000-0000-4000-8000-000000000001'), NULL)$$,
  '42501', 'subsidy_purchase_permission_denied', 'applicants cannot decide');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000002');
SELECT throws_ok($$SELECT public.decide_linked_purchase('c5600000-0000-4000-8000-000000000113', 1, 'approve', NULL, '[]',
    pg_temp.exp('c5500000-0000-4000-8000-000000000003'), NULL)$$,
  '42501', 'subsidy_purchase_self_decision_denied', '会計 cannot approve their own purchase');
SELECT throws_ok($$SELECT public.decide_linked_purchase('c5600000-0000-4000-8000-000000000113', 1, 'reject', NULL, '[]',
    pg_temp.exp('c5500000-0000-4000-8000-000000000003'), '却下')$$,
  '42501', 'subsidy_purchase_self_decision_denied', '会計 cannot reject their own purchase');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000003');
SELECT throws_ok($$SELECT public.decide_linked_purchase('c5600000-0000-4000-8000-000000000115', 1, 'approve', NULL, '[]',
    pg_temp.exp('c5500000-0000-4000-8000-000000000008'), NULL)$$,
  '42501', 'subsidy_purchase_self_decision_denied', 'admin cannot approve their own purchase');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000002');
SELECT throws_ok($$SELECT public.decide_linked_purchase('c5600000-0000-4000-8000-000000000110', 1, 'publish', NULL, '[]',
    pg_temp.exp('c5500000-0000-4000-8000-000000000001'), NULL)$$,
  '22023', 'subsidy_invalid_input', 'unknown decision is refused');
SELECT throws_ok($$SELECT public.decide_linked_purchase('c5600000-0000-4000-8000-000000000110', 1, 'reject', NULL, '[]',
    pg_temp.exp('c5500000-0000-4000-8000-000000000001'), NULL)$$,
  '22023', 'subsidy_reason_required', 'rejection requires a reason');
SELECT throws_ok($$SELECT public.decide_linked_purchase('c5600000-0000-4000-8000-000000000110', 1, 'reject', 'c5700000-0000-4000-8000-000000000002', '[]',
    pg_temp.exp('c5500000-0000-4000-8000-000000000001'), '却下')$$,
  '22023', 'subsidy_invalid_input', 'rejection cannot change the wallet');
SELECT throws_ok($$SELECT public.decide_linked_purchase('c5600000-0000-4000-8000-000000000110', 1, 'refund', NULL, '[]',
    pg_temp.exp('c5500000-0000-4000-8000-000000000001'), NULL)$$,
  '22023', 'subsidy_purchase_state_invalid', 'only approved purchases are reimbursed');
SELECT throws_ok($$SELECT public.decide_linked_purchase('c5600000-0000-4000-8000-000000000110', 1, 'approve', 'c5700000-0000-4000-8000-000000000003', '[]',
    pg_temp.exp('c5500000-0000-4000-8000-000000000001'), NULL)$$,
  '22023', 'subsidy_wallet_invalid', 'approval needs an active wallet');
SELECT throws_ok($$SELECT public.decide_linked_purchase('c5600000-0000-4000-8000-000000000110', 1, 'approve', NULL,
    '[{"subsidy_item_id":"c5500000-0000-4000-8000-000000000002","partial_purchase_confirmed":true}]',
    pg_temp.exp('c5500000-0000-4000-8000-000000000001'), NULL)$$,
  '22023', 'subsidy_invalid_input', 'confirmations must belong to the purchase');
-- Item 01 has the pending sibling purchase 111: combined confirmation fails
-- and the approval of 110 is rolled back with it.
SELECT throws_ok($$SELECT public.decide_linked_purchase('c5600000-0000-4000-8000-000000000110', 1, 'approve', NULL,
    '[{"subsidy_item_id":"c5500000-0000-4000-8000-000000000001","partial_purchase_confirmed":false}]',
    pg_temp.exp('c5500000-0000-4000-8000-000000000001'), NULL)$$,
  '22023', 'subsidy_purchase_confirmation_incomplete', 'a pending sibling purchase blocks receipt confirmation');
RESET ROLE;
SELECT ok(EXISTS (SELECT 1 FROM public.transactions WHERE id = 'c5600000-0000-4000-8000-000000000110' AND approval_status = 'pending' AND version = 1)
  AND (SELECT status FROM public.subsidy_items WHERE id = 'c5500000-0000-4000-8000-000000000001') = 'approved',
  'failed combined approval leaves the purchase and item unchanged');

-- Approve 111 (items 01, 02) without confirmation, then 110 with item 01.
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000002');
INSERT INTO pr5_result SELECT 'approve111', public.decide_linked_purchase('c5600000-0000-4000-8000-000000000111', 1, 'approve',
  'c5700000-0000-4000-8000-000000000002', '[]',
  pg_temp.exp('c5500000-0000-4000-8000-000000000001', 'c5500000-0000-4000-8000-000000000002'), NULL);
INSERT INTO pr5_result SELECT 'approve110', public.decide_linked_purchase('c5600000-0000-4000-8000-000000000110', 1, 'approve', NULL,
  '[{"subsidy_item_id":"c5500000-0000-4000-8000-000000000001","partial_purchase_confirmed":false}]',
  pg_temp.exp('c5500000-0000-4000-8000-000000000001'), NULL);
RESET ROLE;
SELECT ok(EXISTS (SELECT 1 FROM public.transactions WHERE id = 'c5600000-0000-4000-8000-000000000111'
  AND approval_status = 'approved' AND approved_by = 'c5000000-0000-4000-8000-000000000002'
  AND approved_at IS NOT NULL AND financial_account_id = 'c5700000-0000-4000-8000-000000000002'),
  'approval records approver, time and selected wallet');
SELECT is((SELECT body -> 'items' FROM pr5_result WHERE label = 'approve110'),
  jsonb_build_array(jsonb_build_object('id', 'c5500000-0000-4000-8000-000000000001', 'status', 'receipt_received', 'version', 5)),
  'combined confirmation moves the item with one version bump');
SELECT ok(EXISTS (SELECT 1 FROM public.audit_logs WHERE source = 'db_rpc' AND record_id = 'c5600000-0000-4000-8000-000000000110'
  AND new_data -> '_rpc' ->> 'decision' = 'approve'
  AND new_data -> '_rpc' -> 'receipt_confirmations' -> 0 ->> 'subsidy_item_id' = 'c5500000-0000-4000-8000-000000000001'),
  'combined confirmation is audited');
-- Item 01 is now receipt_received: no new purchase can be attached to it.
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
SELECT throws_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000117',
    pg_temp.purchase('2097-08-01', 100, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r117.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000001', 100)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000001'))$$,
  '42501', 'subsidy_transition_consult_required', 'a receipt-confirmed item gains no new purchase');
RESET ROLE;

-- Partial acknowledgement (item 14: requested 10000, purchase 6000).
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
SELECT lives_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000140',
    pg_temp.purchase('2097-08-02', 6000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r140.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000014', 6000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000014'))$$, 'fixture purchase 140');
-- Item 13: rejected history plus one valid purchase.
SELECT lives_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000141',
    pg_temp.purchase('2097-08-03', 4000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r141.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000013', 4000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000013'))$$, 'fixture purchase 141');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000002');
SELECT lives_ok($$SELECT public.decide_linked_purchase('c5600000-0000-4000-8000-000000000141', 1, 'reject', NULL, '[]',
    pg_temp.exp('c5500000-0000-4000-8000-000000000013'), '金額誤り')$$, 'reject purchase 141');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
SELECT throws_ok($$SELECT public.update_linked_purchase('c5600000-0000-4000-8000-000000000141', 2,
    '{"amount":4500}', NULL, pg_temp.exp('c5500000-0000-4000-8000-000000000013'), NULL)$$,
  '42501', 'subsidy_purchase_permission_denied', 'Q3 = B: owner cannot edit a rejected purchase back');
SELECT lives_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000142',
    pg_temp.purchase('2097-08-04', 10000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r142.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000013', 10000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000013'))$$, 'new application after rejection (Q3 = B)');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000002');
SELECT throws_ok($$SELECT public.update_linked_purchase('c5600000-0000-4000-8000-000000000141', 2,
    '{"amount":4500}', NULL, pg_temp.exp('c5500000-0000-4000-8000-000000000013'), 'x')$$,
  '22023', 'subsidy_purchase_state_invalid', 'Q3 = B: a rejected purchase is not resubmitted by 会計 either');
SELECT throws_ok($$SELECT public.decide_linked_purchase('c5600000-0000-4000-8000-000000000140', 1, 'approve', NULL,
    '[{"subsidy_item_id":"c5500000-0000-4000-8000-000000000014","partial_purchase_confirmed":false}]',
    pg_temp.exp('c5500000-0000-4000-8000-000000000014'), NULL)$$,
  '22023', 'subsidy_purchase_partial_confirmation_required', 'partial purchase must be acknowledged');
SELECT lives_ok($$SELECT public.decide_linked_purchase('c5600000-0000-4000-8000-000000000140', 1, 'approve', NULL,
    '[{"subsidy_item_id":"c5500000-0000-4000-8000-000000000014","partial_purchase_confirmed":true}]',
    pg_temp.exp('c5500000-0000-4000-8000-000000000014'), NULL)$$,
  'acknowledged partial purchase is confirmed');
SELECT lives_ok($$SELECT public.decide_linked_purchase('c5600000-0000-4000-8000-000000000142', 1, 'approve', NULL,
    '[{"subsidy_item_id":"c5500000-0000-4000-8000-000000000013","partial_purchase_confirmed":false}]',
    pg_temp.exp('c5500000-0000-4000-8000-000000000013'), NULL)$$,
  'rejected history does not block confirmation by another valid purchase');
SELECT throws_ok($$SELECT public.delete_linked_purchase('c5600000-0000-4000-8000-000000000141', 2,
    pg_temp.exp('c5500000-0000-4000-8000-000000000013'), NULL)$$,
  '42501', 'subsidy_transition_consult_required', 'rejected purchase on a receipt-confirmed item stays as history');
RESET ROLE;
SELECT is(ARRAY(SELECT status::text FROM public.subsidy_items WHERE id IN ('c5500000-0000-4000-8000-000000000013', 'c5500000-0000-4000-8000-000000000014') ORDER BY id),
  ARRAY['receipt_received', 'receipt_received'], 'both items reached receipt_received');

-- Rejected purchases may be soft-deleted by 会計 while items are unlocked.
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
SELECT lives_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000151',
    pg_temp.purchase('2097-08-06', 500, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r151.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000019', 500)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000019'))$$, 'fixture purchase 151');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000002');
SELECT lives_ok($$SELECT public.decide_linked_purchase('c5600000-0000-4000-8000-000000000151', 1, 'reject', NULL, '[]',
    pg_temp.exp('c5500000-0000-4000-8000-000000000019'), '重複')$$, 'reject purchase 151');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
SELECT throws_ok($$SELECT public.delete_linked_purchase('c5600000-0000-4000-8000-000000000151', 2,
    pg_temp.exp('c5500000-0000-4000-8000-000000000019'), NULL)$$,
  '42501', 'subsidy_purchase_permission_denied', 'owner cannot delete a rejected purchase');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000002');
SELECT lives_ok($$SELECT public.delete_linked_purchase('c5600000-0000-4000-8000-000000000151', 2,
    pg_temp.exp('c5500000-0000-4000-8000-000000000019'), NULL)$$,
  'Q3 = B: 会計 soft-deletes a rejected purchase on an unlocked item');

-- Historical approval requires admin (purchase 112 is FY 2096 on item 16).
SELECT throws_ok($$SELECT public.decide_linked_purchase('c5600000-0000-4000-8000-000000000112', 1, 'approve', NULL, '[]',
    pg_temp.exp('c5500000-0000-4000-8000-000000000016'), NULL)$$,
  '42501', 'subsidy_past_year_denied', '会計 cannot approve a past-year purchase');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000003');
SELECT lives_ok($$SELECT public.decide_linked_purchase('c5600000-0000-4000-8000-000000000112', 1, 'approve', NULL, '[]',
    pg_temp.exp('c5500000-0000-4000-8000-000000000016'), NULL)$$,
  'admin approves the past-year purchase');

-- Multi-item confirmation is all-or-nothing: item 16 (lower id) is valid and
-- processed first, item 19 has the pending sibling 152.
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000001');
SELECT lives_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000150',
    pg_temp.purchase('2097-08-05', 3000, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r150.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000016', 1000), pg_temp.alloc('c5500000-0000-4000-8000-000000000019', 2000)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000016', 'c5500000-0000-4000-8000-000000000019'))$$, 'fixture purchase 150');
SELECT lives_ok($$SELECT public.record_subsidy_purchase('c5600000-0000-4000-8000-000000000152',
    pg_temp.purchase('2097-08-07', 700, 'c5300000-0000-4000-8000-000000000001', 'c5000000-0000-4000-8000-000000000001/r152.jpg'),
    jsonb_build_array(pg_temp.alloc('c5500000-0000-4000-8000-000000000019', 700)),
    pg_temp.exp('c5500000-0000-4000-8000-000000000019'))$$, 'fixture pending sibling 152');
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000002');
SELECT throws_ok($$SELECT public.decide_linked_purchase('c5600000-0000-4000-8000-000000000150', 1, 'approve', NULL,
    '[{"subsidy_item_id":"c5500000-0000-4000-8000-000000000019","partial_purchase_confirmed":true},
      {"subsidy_item_id":"c5500000-0000-4000-8000-000000000016","partial_purchase_confirmed":true}]',
    pg_temp.exp('c5500000-0000-4000-8000-000000000016', 'c5500000-0000-4000-8000-000000000019'), NULL)$$,
  '22023', 'subsidy_purchase_confirmation_incomplete', 'one failing item aborts the whole multi-item confirmation');
RESET ROLE;
SELECT ok((SELECT status FROM public.subsidy_items WHERE id = 'c5500000-0000-4000-8000-000000000016') = 'approved'
  AND (SELECT status FROM public.subsidy_items WHERE id = 'c5500000-0000-4000-8000-000000000019') = 'approved'
  AND (SELECT approval_status FROM public.transactions WHERE id = 'c5600000-0000-4000-8000-000000000150') = 'pending',
  'no item was partially confirmed and the approval rolled back');

-- Refund keeps approval identity and works after the filing lock; approval
-- of a purchase on a locked item does not.
UPDATE public.subsidy_items SET filing_locked = true WHERE id = 'c5500000-0000-4000-8000-000000000002';
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000003');
INSERT INTO pr5_result SELECT 'refund111', public.decide_linked_purchase('c5600000-0000-4000-8000-000000000111', 2, 'refund', NULL, '[]',
  pg_temp.exp('c5500000-0000-4000-8000-000000000001', 'c5500000-0000-4000-8000-000000000002'), NULL);
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000002');
SELECT throws_ok($$SELECT public.update_linked_purchase('c5600000-0000-4000-8000-000000000111', 3,
    '{"remarks":"after refund"}', NULL, pg_temp.exp('c5500000-0000-4000-8000-000000000001', 'c5500000-0000-4000-8000-000000000002'), '訂正')$$,
  '42501', 'subsidy_transition_consult_required', 'Q1 = A: refunded content is not edited in place');
SELECT throws_ok($$SELECT public.delete_linked_purchase('c5600000-0000-4000-8000-000000000111', 3,
    pg_temp.exp('c5500000-0000-4000-8000-000000000001', 'c5500000-0000-4000-8000-000000000002'), '削除')$$,
  '42501', 'subsidy_transition_consult_required', 'Q1 = A: refunded purchase is not deleted');
SELECT throws_ok($$SELECT public.delete_linked_purchase('c5600000-0000-4000-8000-000000000120', 6,
    pg_temp.exp('c5500000-0000-4000-8000-000000000015', 'c5500000-0000-4000-8000-000000000020'), '削除')$$,
  '42501', 'subsidy_purchase_locked', 'locked item still freezes deletion');
RESET ROLE;
SELECT ok(EXISTS (SELECT 1 FROM public.transactions WHERE id = 'c5600000-0000-4000-8000-000000000111'
  AND approval_status = 'refunded' AND approved_by = 'c5000000-0000-4000-8000-000000000002'),
  'reimbursement after the filing lock preserves the original approval identity');

-- Confirmed deletion requires a reason (purchase 2 attached earlier, approved).
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5000000-0000-4000-8000-000000000002');
SELECT throws_ok($$SELECT public.delete_linked_purchase('c5600000-0000-4000-8000-000000000002', 2,
    pg_temp.exp('c5500000-0000-4000-8000-000000000003'), NULL)$$,
  '22023', 'subsidy_reason_required', 'confirmed deletion requires a reason');
SELECT lives_ok($$SELECT public.delete_linked_purchase('c5600000-0000-4000-8000-000000000002', 2,
    pg_temp.exp('c5500000-0000-4000-8000-000000000003'), '重複登録')$$,
  'confirmed deletion with a reason');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- K. Status predicate and PR4 invariants
-- ---------------------------------------------------------------------------
SELECT is(
  ARRAY(SELECT s::text FROM unnest(enum_range(NULL::public.approval_status)) AS s
        WHERE private.subsidy_purchase_is_confirmed(s, 'c5000000-0000-4000-8000-000000000002', now())
        ORDER BY s::text),
  ARRAY['accepted', 'approved', 'receipt_received', 'refunded'],
  'confirmed set with a recorded approver');
SELECT is(
  ARRAY(SELECT s::text FROM unnest(enum_range(NULL::public.approval_status)) AS s
        WHERE private.subsidy_purchase_is_confirmed(s, NULL, NULL)
        ORDER BY s::text),
  ARRAY['approved', 'refunded'],
  'legacy accepted / receipt_received need an approver; received is never confirmed');
SELECT throws_ok($$INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
  VALUES ('c5500000-0000-4000-8000-000000000018', 'c5600000-0000-4000-8000-000000000150', 'purchase', 999999, 'c5000000-0000-4000-8000-000000000002')$$,
  '23514', NULL, 'PR4 deferred allocation invariant still fails');

SELECT * FROM finish();
ROLLBACK;
