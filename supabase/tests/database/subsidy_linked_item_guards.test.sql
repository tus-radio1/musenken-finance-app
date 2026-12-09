-- pgTAP: Issue #90 PR6c. Data API guard on the group, applicant, fiscal year
-- and requested amount (申請額) of linked items that carry links; refusal of
-- soft deletes that would strand linked purchases (PR6a review S1); the
-- requested amount stays fixed in 領収書受領済 (review S2); the filing audit
-- records the effective partial acknowledgement (review N1).
-- Spec: .claude/docs/plans/subsidy-pr6-spec.md sections 3.4, 7 and 9.1.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT no_plan();

CREATE FUNCTION pg_temp.act(p_user uuid)
RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated')::text, true);
$$;
CREATE FUNCTION pg_temp.itemv(p_id uuid)
RETURNS integer LANGUAGE sql SECURITY DEFINER AS $$
  SELECT si.version FROM public.subsidy_items AS si WHERE si.id = p_id;
$$;
CREATE FUNCTION pg_temp.txv(p_id uuid)
RETURNS integer LANGUAGE sql SECURITY DEFINER AS $$
  SELECT t.version FROM public.transactions AS t WHERE t.id = p_id;
$$;
CREATE FUNCTION pg_temp.exp(VARIADIC p_ids uuid[])
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object('id', si.id, 'status', si.status, 'version', si.version)
    ORDER BY si.id), '[]'::jsonb)
  FROM public.subsidy_items AS si WHERE si.id = ANY (p_ids);
$$;
CREATE FUNCTION pg_temp.st(
  p_id uuid, p_to public.subsidy_status, p_reason text, p_dry boolean, p_partial boolean DEFAULT NULL
)
RETURNS jsonb LANGUAGE sql AS $$
  SELECT public.set_subsidy_status(
    p_id, (SELECT si.status FROM public.subsidy_items AS si WHERE si.id = p_id),
    pg_temp.itemv(p_id), p_to, p_reason, NULL, p_dry, p_partial);
$$;
-- Item content as stored (definer: soft-deleted rows are hidden by RLS).
CREATE FUNCTION pg_temp.item_row(p_id uuid)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT to_jsonb(si) - 'updated_at' FROM public.subsidy_items AS si WHERE si.id = p_id;
$$;
CREATE FUNCTION pg_temp.last_rpc(p_id uuid)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT a.new_data -> '_rpc' FROM public.audit_logs AS a
  WHERE a.record_id = p_id::text AND a.source = 'db_rpc'
  ORDER BY a.changed_at DESC, a.id DESC LIMIT 1;
$$;
GRANT EXECUTE ON FUNCTION pg_temp.itemv(uuid), pg_temp.txv(uuid), pg_temp.exp(uuid[]),
  pg_temp.item_row(uuid), pg_temp.last_rpc(uuid) TO authenticated;

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------
-- Users: 01 applicant, 02 会計, 03 admin.
INSERT INTO auth.users (id, email)
SELECT ('c6c00000-0000-4000-8000-0000000001' || lpad(n::text, 2, '0'))::uuid,
       'pr6c-guard-' || n || '@example.test'
FROM generate_series(1, 3) AS n;
INSERT INTO public.profiles (id, name, student_number, grade)
SELECT u.id, 'PR6c guard ' || right(u.id::text, 2), '99612' || right(u.id::text, 2), 2
FROM auth.users AS u WHERE u.id::text LIKE 'c6c00000-0000-4000-8000-0000000001%'
ON CONFLICT (id) DO NOTHING;
INSERT INTO public.accounting_groups (id, name, type) VALUES
  ('c6c30000-0000-4000-8000-000000000001', 'PR6c guard group G', 'general'),
  ('c6c30000-0000-4000-8000-000000000002', 'PR6c guard group H', 'general');
INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('c6c10000-0000-4000-8000-000000000001', 'PR6c guard member', 'general', 'c6c30000-0000-4000-8000-000000000001'),
  ('c6c10000-0000-4000-8000-000000000002', '会計', 'accounting', NULL),
  ('c6c10000-0000-4000-8000-000000000003', 'PR6c guard admin', 'admin', NULL);
INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('c6c00000-0000-4000-8000-000000000101', 'c6c10000-0000-4000-8000-000000000001'),
  ('c6c00000-0000-4000-8000-000000000102', 'c6c10000-0000-4000-8000-000000000002'),
  ('c6c00000-0000-4000-8000-000000000103', 'c6c10000-0000-4000-8000-000000000003');

UPDATE public.fiscal_years SET is_current = false WHERE is_current;
INSERT INTO public.fiscal_years (year, start_date, end_date, is_current) VALUES
  (2088, DATE '2088-04-01', DATE '2089-03-31', false),
  (2089, DATE '2089-04-01', DATE '2090-03-31', true);
INSERT INTO public.financial_accounts (id, name, type, is_active, display_order) VALUES
  ('c6c70000-0000-4000-8000-000000000001', 'PR6c guard cash', 'cash', true, -2200);

-- Items (all group G, applicant 01, requested 10000, approved 8000):
--   01 linked approved, approved purchase       02 linked approved, grant link only
--   03 linked approved, no links                04 legacy approved
--   05 linked approved, refunded purchase       06 linked approved, pending purchase
--   07 linked approved, rejected + deleted purchases only
--   08 linked receipt_received, partial purchase (7000)
--   09 linked receipt_received, full purchase   10 linked approved, partial purchase (6000)
--   11 linked approved, pending purchase deleted in D (S1 recovery path)
INSERT INTO public.subsidy_items (
  id, category, term, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, approved_amount, justification, status, ledger_mode, remarks
)
SELECT ('c6c50000-0000-4000-8000-0000000000' || lpad(v.n::text, 2, '0'))::uuid,
  'activity', 1, 'equipment', 'c6c30000-0000-4000-8000-000000000001',
  'c6c00000-0000-4000-8000-000000000101', 2089,
  'PR6c guard item ' || v.n, 10000, 8000, 'r', v.status::public.subsidy_status, v.mode, 'remarks'
FROM (VALUES
  (1, 'approved', 'linked'), (2, 'approved', 'linked'), (3, 'approved', 'linked'),
  (4, 'approved', 'legacy_virtual'), (5, 'approved', 'linked'), (6, 'approved', 'linked'),
  (7, 'approved', 'linked'), (8, 'receipt_received', 'linked'), (9, 'receipt_received', 'linked'),
  (10, 'approved', 'linked'), (11, 'approved', 'linked')
) AS v(n, status, mode);

INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, transaction_kind, approval_status, created_by,
  approved_by, approved_at, receipt_url, deleted_at
)
SELECT ('c6c60000-0000-4000-8000-0000000000' || v.n)::uuid,
  DATE '2089-05-01', v.amount, 'PR6c guard tx ' || v.n, 'c6c30000-0000-4000-8000-000000000001', 2089,
  'c6c70000-0000-4000-8000-000000000001', v.kind, v.status::public.approval_status,
  'c6c00000-0000-4000-8000-000000000101',
  CASE WHEN v.status = 'pending' THEN NULL ELSE 'c6c00000-0000-4000-8000-000000000102'::uuid END,
  CASE WHEN v.status = 'pending' THEN NULL ELSE now() END,
  'c6c00000-0000-4000-8000-000000000101/g' || v.n || '.jpg', CASE WHEN v.deleted THEN now() END
FROM (VALUES
  ('11', -6000, 'expense', 'approved', false),
  ('21', 5000, 'income', 'pending', false),
  ('51', -4000, 'expense', 'refunded', false),
  ('61', -3000, 'expense', 'pending', false),
  ('71', -2000, 'expense', 'rejected', false),
  ('72', -1000, 'expense', 'approved', true),
  ('81', -7000, 'expense', 'approved', false),
  ('91', -10000, 'expense', 'approved', false),
  ('99', -6000, 'expense', 'approved', false),
  ('98', -10000, 'expense', 'pending', false)
) AS v(n, amount, kind, status, deleted);
INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
SELECT ('c6c50000-0000-4000-8000-0000000000' || v.item)::uuid,
  ('c6c60000-0000-4000-8000-0000000000' || v.tx)::uuid, v.role, v.amount,
  'c6c00000-0000-4000-8000-000000000102'
FROM (VALUES
  ('01', '11', 'purchase', 6000), ('02', '21', 'grant', 5000), ('05', '51', 'purchase', 4000),
  ('06', '61', 'purchase', 3000), ('07', '71', 'purchase', 2000), ('07', '72', 'purchase', 1000),
  ('08', '81', 'purchase', 7000), ('09', '91', 'purchase', 10000), ('10', '99', 'purchase', 6000),
  ('11', '98', 'purchase', 10000)
) AS v(item, tx, role, amount);
SET CONSTRAINTS ALL IMMEDIATE;

-- ---------------------------------------------------------------------------
-- A. Catalog
-- ---------------------------------------------------------------------------
SELECT ok(
  (SELECT NOT p.prosecdef AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
      AND p.proconfig = ARRAY['search_path=""']
      AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')
   FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'private.guard_subsidy_items_linked_content()'::regprocedure),
  'the guard is SECURITY INVOKER, owned by postgres, search_path empty, not executable by API roles');
SELECT ok(
  (SELECT p.prosecdef AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
      AND p.proconfig = ARRAY['search_path=""']
      AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND has_function_privilege('service_role', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
   FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'private.subsidy_item_has_active_links(uuid)'::regprocedure),
  'the active-link helper is definer with an empty search_path, callable by the invoker guard only');
SELECT ok(
  (SELECT t.tgenabled = 'O' AND (t.tgtype & 2) = 2 AND (t.tgtype & 16) = 16 AND (t.tgtype & 1) = 1
   FROM pg_catalog.pg_trigger AS t
   WHERE t.tgrelid = 'public.subsidy_items'::regclass AND t.tgname = 'guard_subsidy_items_linked_content'),
  'guard_subsidy_items_linked_content is an enabled BEFORE UPDATE row trigger');
SELECT is(
  (SELECT pg_catalog.string_agg(t.tgname, ',' ORDER BY t.tgname) FROM pg_catalog.pg_trigger AS t
   WHERE t.tgrelid = 'public.subsidy_items'::regclass AND NOT t.tgisinternal
     AND t.tgname LIKE 'guard_subsidy_items_%'),
  'guard_subsidy_items_filing_freeze,guard_subsidy_items_grant_revision,guard_subsidy_items_ledger_mode,guard_subsidy_items_linked_content,guard_subsidy_items_purchase_revision,guard_subsidy_items_write',
  'grant revision guard coexists with filing-freeze and linked-content guards');
SELECT ok(
  (SELECT p.prosecdef AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
      AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
   FROM pg_catalog.pg_proc AS p WHERE p.oid = 'public.soft_delete_subsidy_item(uuid)'::regprocedure),
  'soft_delete_subsidy_item keeps its definer, owner and authenticated-only API grant');
SELECT is(
  (SELECT count(*) FROM pg_catalog.pg_proc AS p JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'set_subsidy_status'),
  1::bigint, 'exactly one set_subsidy_status overload remains');
SELECT ok(
  (SELECT p.prosecdef AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
      AND p.proconfig = ARRAY['search_path=""']
      AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')
   FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'public.set_subsidy_status(uuid,public.subsidy_status,integer,public.subsidy_status,text,integer,boolean,boolean)'::regprocedure),
  'set_subsidy_status keeps definer, owner, empty search_path and authenticated-only EXECUTE');
SELECT is((SELECT value FROM public.system_config WHERE key = 'subsidy_linked_ledger_enabled'), 'false',
  'the linked ledger flag stays false');

-- ---------------------------------------------------------------------------
-- B. Guarded columns on linked items with links (会計 and admin, Data API)
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6c00000-0000-4000-8000-000000000102');
SELECT throws_ok(
  pg_catalog.format('UPDATE public.subsidy_items SET %I = %s WHERE id = %L', v.col, v.val, v.item),
  '42501', 'subsidy_item_linked_content_locked',
  '会計 cannot change ' || v.col || ' of a linked item with ' || v.kind)
FROM (VALUES
  ('accounting_group_id', '''c6c30000-0000-4000-8000-000000000002''', 'c6c50000-0000-4000-8000-000000000001', 'a purchase link'),
  ('applicant_id', '''c6c00000-0000-4000-8000-000000000103''', 'c6c50000-0000-4000-8000-000000000001', 'a purchase link'),
  ('fiscal_year_id', '2088', 'c6c50000-0000-4000-8000-000000000001', 'a purchase link'),
  ('requested_amount', '12000', 'c6c50000-0000-4000-8000-000000000001', 'a purchase link'),
  ('requested_amount', '9000', 'c6c50000-0000-4000-8000-000000000001', 'a purchase link (lowering)'),
  ('accounting_group_id', '''c6c30000-0000-4000-8000-000000000002''', 'c6c50000-0000-4000-8000-000000000002', 'a grant link only'),
  ('requested_amount', '12000', 'c6c50000-0000-4000-8000-000000000002', 'a grant link only'),
  ('requested_amount', '12000', 'c6c50000-0000-4000-8000-000000000007', 'only rejected/deleted purchase links')
) AS v(col, val, item, kind);
SELECT pg_temp.act('c6c00000-0000-4000-8000-000000000103');
SELECT throws_ok(
  pg_catalog.format('UPDATE public.subsidy_items SET %I = %s WHERE id = %L', v.col, v.val,
    'c6c50000-0000-4000-8000-000000000001'),
  '42501', 'subsidy_item_linked_content_locked', 'admin cannot change ' || v.col || ' of a linked item with links')
FROM (VALUES
  ('accounting_group_id', '''c6c30000-0000-4000-8000-000000000002'''),
  ('applicant_id', '''c6c00000-0000-4000-8000-000000000102'''),
  ('fiscal_year_id', '2088'),
  ('requested_amount', '12000')
) AS v(col, val);

-- A refused group change fails before the deferred PR4 I4 check is queued.
SELECT throws_ok(
  $$UPDATE public.subsidy_items SET accounting_group_id = 'c6c30000-0000-4000-8000-000000000002'
      WHERE id = 'c6c50000-0000-4000-8000-000000000001';
    SET CONSTRAINTS ALL IMMEDIATE$$,
  '42501', 'subsidy_item_linked_content_locked', 'a group change is refused early, not by the deferred I4 check (23514)');

-- Unchanged values and other columns pass.
SELECT lives_ok(
  $$UPDATE public.subsidy_items
    SET accounting_group_id = accounting_group_id, applicant_id = applicant_id,
        fiscal_year_id = fiscal_year_id, requested_amount = requested_amount
    WHERE id = 'c6c50000-0000-4000-8000-000000000001'$$,
  'a full-row update repeating the guarded values passes');
SELECT lives_ok(
  $$UPDATE public.subsidy_items SET name = 'PR6c renamed', remarks = '備考', justification = 'j2'
    WHERE id = 'c6c50000-0000-4000-8000-000000000001'$$,
  'name, 備考 and justification stay editable on a linked item with links');
RESET ROLE;
SELECT ok(
  (SELECT si.name = 'PR6c renamed' AND si.requested_amount = 10000
      AND si.accounting_group_id = 'c6c30000-0000-4000-8000-000000000001'
      AND si.applicant_id = 'c6c00000-0000-4000-8000-000000000101' AND si.fiscal_year_id = 2089
   FROM public.subsidy_items AS si WHERE si.id = 'c6c50000-0000-4000-8000-000000000001'),
  'the guarded values are unchanged and the allowed edit applied');

-- Linked items without links and legacy items are untouched (spec Q-T2).
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6c00000-0000-4000-8000-000000000102');
SELECT lives_ok(
  $$UPDATE public.subsidy_items SET requested_amount = 12000, applicant_id = 'c6c00000-0000-4000-8000-000000000103',
      fiscal_year_id = 2088
    WHERE id IN ('c6c50000-0000-4000-8000-000000000003', 'c6c50000-0000-4000-8000-000000000004')$$,
  '会計 may change the guarded columns of a link-less linked item and of a legacy item');
SELECT lives_ok(
  $$UPDATE public.subsidy_items SET accounting_group_id = 'c6c30000-0000-4000-8000-000000000002'
    WHERE id = 'c6c50000-0000-4000-8000-000000000003'$$,
  '会計 may move a link-less linked item to another group');
RESET ROLE;
SELECT is(
  (SELECT pg_catalog.string_agg(si.requested_amount::text || '/' || si.fiscal_year_id::text, ',' ORDER BY si.id)
   FROM public.subsidy_items AS si
   WHERE si.id IN ('c6c50000-0000-4000-8000-000000000003', 'c6c50000-0000-4000-8000-000000000004')),
  '12000/2088,12000/2088', 'the link-less linked item and the legacy item were updated');

-- The applicant hits the guard too (Data API); 備考 via the RPC stays available.
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6c00000-0000-4000-8000-000000000101');
SELECT throws_ok(
  $$UPDATE public.subsidy_items SET requested_amount = 12000 WHERE id = 'c6c50000-0000-4000-8000-000000000001'$$,
  '42501', 'subsidy_item_linked_content_locked', 'the applicant cannot change the requested amount of a linked item with links');
SELECT is(
  (public.update_own_subsidy_item('c6c50000-0000-4000-8000-000000000001', 'approved',
     '{"remarks":"申請者の備考"}'::jsonb) ->> 'id'),
  'c6c50000-0000-4000-8000-000000000001', 'the applicant keeps 備考 edits through update_own_subsidy_item');
RESET ROLE;

-- Trusted writers are not bound by the Data API guard.
SET LOCAL ROLE service_role;
SELECT lives_ok(
  $$UPDATE public.subsidy_items SET requested_amount = 11000 WHERE id = 'c6c50000-0000-4000-8000-000000000001'$$,
  'service_role may still change the requested amount');
RESET ROLE;
SELECT lives_ok(
  $$UPDATE public.subsidy_items SET requested_amount = 10000 WHERE id = 'c6c50000-0000-4000-8000-000000000001'$$,
  'the migration owner may still change the requested amount');

-- ---------------------------------------------------------------------------
-- C. S2: the requested amount stays fixed in 領収書受領済; C -> S filing
--    keeps the acknowledgement given at entry (N1: audit records it)
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6c00000-0000-4000-8000-000000000102');
SELECT throws_ok(
  $$UPDATE public.subsidy_items SET requested_amount = 20000 WHERE id = 'c6c50000-0000-4000-8000-000000000008'$$,
  '42501', 'subsidy_item_linked_content_locked',
  '会計 cannot raise the requested amount of an item in 領収書受領済 (S2)');
SELECT is((pg_temp.st('c6c50000-0000-4000-8000-000000000008', 'receipt_submitted', NULL, false) ->> 'applied'),
  'true', 'C -> S of a partial purchase executes without a new acknowledgement');
SELECT is(
  (SELECT f.snapshot -> 'totals' ->> 'requested_amount' || '/' || (f.snapshot -> 'totals' ->> 'partial_purchase_confirmed')
   FROM public.subsidy_item_filings AS f WHERE f.subsidy_item_id = 'c6c50000-0000-4000-8000-000000000008'),
  '10000/true', 'the snapshot records the unchanged requested amount and the acknowledgement');
SELECT is(
  (SELECT jsonb_build_object('effective', r -> 'partial_purchase_confirmed', 'input', r -> 'partial_purchase_confirmed_input')
   FROM pg_temp.last_rpc('c6c50000-0000-4000-8000-000000000008') AS r),
  '{"effective": true, "input": null}'::jsonb,
  'N1: the C -> S audit records the effective acknowledgement and the raw parameter');
SELECT is((pg_temp.st('c6c50000-0000-4000-8000-000000000009', 'receipt_submitted', NULL, false) ->> 'applied'),
  'true', 'C -> S of a full purchase executes');
SELECT is(
  (SELECT jsonb_build_object('effective', r -> 'partial_purchase_confirmed', 'input', r -> 'partial_purchase_confirmed_input')
   FROM pg_temp.last_rpc('c6c50000-0000-4000-8000-000000000009') AS r),
  '{"effective": false, "input": null}'::jsonb, 'N1: a full purchase is audited as not acknowledged');
SELECT is((pg_temp.st('c6c50000-0000-4000-8000-000000000010', 'receipt_received', NULL, false, true) ->> 'applied'),
  'true', 'V -> C with the partial acknowledgement executes');
SELECT is(
  (SELECT jsonb_build_object('effective', r -> 'partial_purchase_confirmed', 'input', r -> 'partial_purchase_confirmed_input')
   FROM pg_temp.last_rpc('c6c50000-0000-4000-8000-000000000010') AS r),
  '{"effective": true, "input": true}'::jsonb, 'N1: V -> C audits the given acknowledgement');
SELECT is((pg_temp.st('c6c50000-0000-4000-8000-000000000010', 'receipt_submitted', '提出', false) ->> 'applied'),
  'true', 'C -> S after V -> C executes');
SELECT is(
  (SELECT r -> 'partial_purchase_confirmed' FROM pg_temp.last_rpc('c6c50000-0000-4000-8000-000000000010') AS r),
  'true'::jsonb, 'N1: the later C -> S records the acknowledgement given at entry into C');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- D. S1: no soft delete of a linked item whose purchases still need it
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6c00000-0000-4000-8000-000000000102');
SELECT throws_ok(
  pg_catalog.format('SELECT public.soft_delete_subsidy_item(%L)', v.item),
  '42501', 'subsidy_item_linked_delete_locked', '会計 cannot soft-delete a linked item with ' || v.kind)
FROM (VALUES
  ('c6c50000-0000-4000-8000-000000000001', 'an approved purchase'),
  ('c6c50000-0000-4000-8000-000000000005', 'a refunded purchase'),
  ('c6c50000-0000-4000-8000-000000000006', 'a pending purchase'),
  ('c6c50000-0000-4000-8000-000000000002', 'a pending grant'),
  ('c6c50000-0000-4000-8000-000000000011', 'another pending purchase')
) AS v(item, kind);
SELECT pg_temp.act('c6c00000-0000-4000-8000-000000000103');
SELECT throws_ok(
  $$SELECT public.soft_delete_subsidy_item('c6c50000-0000-4000-8000-000000000005')$$,
  '42501', 'subsidy_item_linked_delete_locked', 'admin cannot soft-delete it through the RPC either');
SELECT throws_ok(
  $$UPDATE public.subsidy_items SET deleted_at = now() WHERE id = 'c6c50000-0000-4000-8000-000000000005'$$,
  '42501', 'subsidy_item_linked_delete_locked', 'admin cannot soft-delete it through the Data API');
SELECT throws_ok(
  $$SELECT public.soft_delete_subsidy_item('c6c50000-0000-4000-8000-000000000008')$$,
  '42501', 'subsidy_item_filing_locked', 'a filed item still reports the filing lock');
RESET ROLE;
SELECT ok(
  (SELECT bool_and(si.deleted_at IS NULL) FROM public.subsidy_items AS si
   WHERE si.id IN ('c6c50000-0000-4000-8000-000000000001', 'c6c50000-0000-4000-8000-000000000002',
                   'c6c50000-0000-4000-8000-000000000005', 'c6c50000-0000-4000-8000-000000000006',
                   'c6c50000-0000-4000-8000-000000000008')),
  'refused soft deletes changed nothing');

SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6c00000-0000-4000-8000-000000000102');
SELECT is(public.soft_delete_subsidy_item('c6c50000-0000-4000-8000-000000000007'),
  'c6c50000-0000-4000-8000-000000000007'::uuid, 'only rejected or deleted purchases left: the item can be soft-deleted');
SELECT is(public.soft_delete_subsidy_item('c6c50000-0000-4000-8000-000000000003'),
  'c6c50000-0000-4000-8000-000000000003'::uuid, 'a linked item without links can be soft-deleted');
SELECT is(public.soft_delete_subsidy_item('c6c50000-0000-4000-8000-000000000004'),
  'c6c50000-0000-4000-8000-000000000004'::uuid, 'a legacy item can be soft-deleted');

-- The refunded purchase is unlinked through the admin correction first;
-- afterwards the item can be deleted (the S1 recovery path).
SELECT pg_temp.act('c6c00000-0000-4000-8000-000000000103');
SELECT is(
  (public.correct_linked_purchase_allocation('c6c60000-0000-4000-8000-000000000051',
     pg_temp.txv('c6c60000-0000-4000-8000-000000000051'), '[]'::jsonb,
     pg_temp.exp('c6c50000-0000-4000-8000-000000000005'), '誤った紐付け', false) ->> 'applied'),
  'true', 'the admin unlinks the refunded purchase');
SELECT is(public.soft_delete_subsidy_item('c6c50000-0000-4000-8000-000000000005'),
  'c6c50000-0000-4000-8000-000000000005'::uuid, 'then the item can be soft-deleted');
RESET ROLE;

-- Recovery for a mis-linked pending purchase: its owner deletes the purchase
-- (delete_linked_purchase), then the item can be soft-deleted.
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6c00000-0000-4000-8000-000000000101');
SELECT is(
  (public.delete_linked_purchase('c6c60000-0000-4000-8000-000000000098',
     pg_temp.txv('c6c60000-0000-4000-8000-000000000098'),
     pg_temp.exp('c6c50000-0000-4000-8000-000000000011'), NULL) ->> 'approval_status'),
  'pending', 'the owner deletes the mis-linked pending purchase');
SELECT pg_temp.act('c6c00000-0000-4000-8000-000000000102');
SELECT is(public.soft_delete_subsidy_item('c6c50000-0000-4000-8000-000000000011'),
  'c6c50000-0000-4000-8000-000000000011'::uuid, 'then the item with the deleted pending purchase can be soft-deleted');
RESET ROLE;

-- Trusted writers keep their behaviour.
SELECT lives_ok(
  $$UPDATE public.subsidy_items SET deleted_at = now() WHERE id = 'c6c50000-0000-4000-8000-000000000006'$$,
  'the migration owner is not bound by the Data API soft-delete guard');

SELECT * FROM finish();
ROLLBACK;
