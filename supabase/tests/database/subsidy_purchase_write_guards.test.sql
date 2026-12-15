-- pgTAP: Issue #90 PR5c. Direct writes to linked purchase transactions are
-- closed for Data API callers, and update_own_subsidy_item refuses receipt
-- patches on linked items. Spec: .claude/docs/plans/subsidy-pr5-spec.md §7.1, §8.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap;
SELECT no_plan();

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.act(p_user uuid)
RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated')::text, true);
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
CREATE FUNCTION pg_temp.tx(p_id uuid)
RETURNS public.transactions LANGUAGE sql SECURITY DEFINER AS $$
  SELECT t FROM public.transactions AS t WHERE t.id = p_id;
$$;

-- ---------------------------------------------------------------------------
-- A. Catalog
-- ---------------------------------------------------------------------------
SELECT ok(EXISTS (
    SELECT 1 FROM pg_catalog.pg_trigger AS t
    WHERE t.tgrelid = 'public.transactions'::regclass
      AND t.tgname = 'subsidy_purchase_direct_write_guard'
      AND t.tgfoid = 'private.guard_subsidy_purchase_direct_writes()'::regprocedure
      AND t.tgenabled = 'O'
      -- ROW (1) | BEFORE (2) | UPDATE (16)
      AND t.tgtype = 19
  ), 'BEFORE UPDATE row trigger guards linked purchase writes');
SELECT ok((
    SELECT NOT p.prosecdef AND p.proconfig @> ARRAY['search_path=""']
      AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
    FROM pg_catalog.pg_proc AS p
    WHERE p.oid = 'private.guard_subsidy_purchase_direct_writes()'::regprocedure
  ), 'guard function: invoker, empty search path, owned by postgres');
SELECT ok(
  NOT has_function_privilege('authenticated', 'private.guard_subsidy_purchase_direct_writes()', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'private.guard_subsidy_purchase_direct_writes()', 'EXECUTE')
  AND NOT has_function_privilege('service_role', 'private.guard_subsidy_purchase_direct_writes()', 'EXECUTE'),
  'nobody can call the guard function directly');
SELECT ok((
    SELECT p.prosecdef AND p.proconfig @> ARRAY['search_path=""']
      AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
      AND has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE')
    FROM pg_catalog.pg_proc AS p
    WHERE p.oid = 'public.update_own_subsidy_item(uuid,public.subsidy_status,jsonb)'::regprocedure
  ), 'update_own_subsidy_item keeps definer, search path, owner and ACL');
SELECT ok((
    SELECT pg_catalog.strpos(p.prosrc, 'is_tier7') > 0
      AND pg_catalog.strpos(p.prosrc, 'password_change_pending') > 0
    FROM pg_catalog.pg_proc AS p
    WHERE p.oid = 'public.update_own_subsidy_item(uuid,public.subsidy_status,jsonb)'::regprocedure
  ), 'update_own_subsidy_item keeps the Tier 7 and password gates');
SELECT is((SELECT value FROM public.system_config WHERE key = 'subsidy_linked_ledger_enabled'), 'false',
  'the feature flag stays false');

-- ---------------------------------------------------------------------------
-- Fixtures: 01 applicant A, 02 会計, 03 admin, 04 applicant B.
-- ---------------------------------------------------------------------------
INSERT INTO auth.users (id, email)
SELECT ('c5c00000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid,
       'pr5c-user-' || n || '@example.test'
FROM generate_series(1, 4) AS n;
INSERT INTO public.profiles (id, name, student_number, grade)
SELECT u.id, 'PR5c ' || right(u.id::text, 2), '99600' || right(u.id::text, 2), 2
FROM auth.users AS u
WHERE u.id::text LIKE 'c5c00000-0000-4000-8000-%'
ON CONFLICT (id) DO NOTHING;
INSERT INTO public.accounting_groups (id, name, type) VALUES
  ('c5c30000-0000-4000-8000-000000000001', 'PR5c group G', 'general');
INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('c5c10000-0000-4000-8000-000000000001', 'PR5c member', 'general', NULL),
  ('c5c10000-0000-4000-8000-000000000002', '会計', 'accounting', NULL),
  ('c5c10000-0000-4000-8000-000000000003', 'PR5c admin', 'admin', NULL);
INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('c5c00000-0000-4000-8000-000000000001', 'c5c10000-0000-4000-8000-000000000001'),
  ('c5c00000-0000-4000-8000-000000000002', 'c5c10000-0000-4000-8000-000000000002'),
  ('c5c00000-0000-4000-8000-000000000003', 'c5c10000-0000-4000-8000-000000000003'),
  ('c5c00000-0000-4000-8000-000000000004', 'c5c10000-0000-4000-8000-000000000001');

UPDATE public.fiscal_years SET is_current = false WHERE is_current;
INSERT INTO public.fiscal_years (year, start_date, end_date, is_current) VALUES
  (2097, DATE '2097-04-01', DATE '2098-03-31', true);
INSERT INTO public.financial_accounts (id, name, type, is_active, display_order) VALUES
  ('c5c70000-0000-4000-8000-000000000001', 'PR5c cash', 'cash', true, -1000),
  ('c5c70000-0000-4000-8000-000000000002', 'PR5c bank', 'bank', true, -999);

-- Items (group G, FY 2097, applicant A):
--   01 linked approved          02 linked approved, filing locked
--   03 legacy approved          04 linked approved with an item receipt
--   05 linked pending           06 linked approved owned by B
INSERT INTO public.subsidy_items (
  id, category, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, approved_amount, justification, status, ledger_mode,
  filing_locked, receipt_url
)
SELECT ('c5c50000-0000-4000-8000-0000000000' || lpad(v.n::text, 2, '0'))::uuid,
  'activity', 'equipment', 'c5c30000-0000-4000-8000-000000000001', v.applicant::uuid, 2097,
  'PR5c item ' || v.n, 10000, 8000, 'r', v.status::public.subsidy_status, v.mode, v.locked, v.receipt
FROM (VALUES
  (1, 'c5c00000-0000-4000-8000-000000000001', 'approved', 'linked', false, NULL),
  (2, 'c5c00000-0000-4000-8000-000000000001', 'approved', 'linked', true, NULL),
  (3, 'c5c00000-0000-4000-8000-000000000001', 'approved', 'legacy_virtual', false, NULL),
  (4, 'c5c00000-0000-4000-8000-000000000001', 'approved', 'linked', false, 'c5c00000-0000-4000-8000-000000000001/item4.jpg'),
  (5, 'c5c00000-0000-4000-8000-000000000001', 'pending', 'linked', false, NULL),
  (6, 'c5c00000-0000-4000-8000-000000000004', 'approved', 'linked', false, NULL)
) AS v(n, applicant, status, mode, locked, receipt);

-- Transactions (group G, FY 2097, wallet cash):
--   10 A pending purchase on item 01        11 A approved purchase on item 01
--   12 A approved purchase on locked 02     13 A pending purchase on item 01 (deleted later)
--   14 grant income on item 01 (pending)    20/21 unlinked A pending expenses
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, transaction_kind, approval_status, created_by,
  approved_by, approved_at, receipt_url
)
SELECT ('c5c60000-0000-4000-8000-0000000000' || v.n)::uuid, DATE '2097-06-01', v.amount, 'PR5c tx ' || v.n,
  'c5c30000-0000-4000-8000-000000000001', 2097, 'c5c70000-0000-4000-8000-000000000001',
  v.kind, v.status::public.approval_status, v.creator::uuid, v.approver::uuid,
  CASE WHEN v.approver IS NULL THEN NULL ELSE TIMESTAMPTZ '2097-06-02' END,
  CASE WHEN v.kind = 'expense' THEN 'c5c00000-0000-4000-8000-000000000001/t' || v.n || '.jpg' END
FROM (VALUES
  ('10', -3000, 'expense', 'pending', 'c5c00000-0000-4000-8000-000000000001', NULL),
  ('11', -3000, 'expense', 'approved', 'c5c00000-0000-4000-8000-000000000001', 'c5c00000-0000-4000-8000-000000000002'),
  ('12', -3000, 'expense', 'approved', 'c5c00000-0000-4000-8000-000000000001', 'c5c00000-0000-4000-8000-000000000002'),
  ('13', -1000, 'expense', 'pending', 'c5c00000-0000-4000-8000-000000000001', NULL),
  ('14', 2000, 'income', 'pending', 'c5c00000-0000-4000-8000-000000000003', NULL),
  ('20', -500, 'expense', 'pending', 'c5c00000-0000-4000-8000-000000000001', NULL),
  ('21', -500, 'expense', 'pending', 'c5c00000-0000-4000-8000-000000000001', NULL)
) AS v(n, amount, kind, status, creator, approver);
INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by) VALUES
  ('c5c50000-0000-4000-8000-000000000001', 'c5c60000-0000-4000-8000-000000000010', 'purchase', 3000, 'c5c00000-0000-4000-8000-000000000002'),
  ('c5c50000-0000-4000-8000-000000000001', 'c5c60000-0000-4000-8000-000000000011', 'purchase', 3000, 'c5c00000-0000-4000-8000-000000000002'),
  ('c5c50000-0000-4000-8000-000000000002', 'c5c60000-0000-4000-8000-000000000012', 'purchase', 3000, 'c5c00000-0000-4000-8000-000000000002'),
  ('c5c50000-0000-4000-8000-000000000001', 'c5c60000-0000-4000-8000-000000000013', 'purchase', 1000, 'c5c00000-0000-4000-8000-000000000002'),
  ('c5c50000-0000-4000-8000-000000000001', 'c5c60000-0000-4000-8000-000000000014', 'grant', 2000, 'c5c00000-0000-4000-8000-000000000002');
SET CONSTRAINTS ALL IMMEDIATE;

SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5c00000-0000-4000-8000-000000000002');
SELECT ok(public.is_accounting_or_admin() AND NOT public.is_admin(), 'fixture: actor 02 is 会計');
SELECT pg_temp.act('c5c00000-0000-4000-8000-000000000003');
SELECT ok(public.is_admin(), 'fixture: actor 03 is admin');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- B. Direct writes to linked purchases are refused for every Data API caller
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5c00000-0000-4000-8000-000000000001');
SELECT throws_ok($$UPDATE public.transactions SET description = 'owner edit' WHERE id = 'c5c60000-0000-4000-8000-000000000010'$$,
  '42501', 'subsidy_purchase_rpc_required', 'owner cannot edit the description directly');
SELECT throws_ok($$UPDATE public.transactions SET remarks = 'owner note' WHERE id = 'c5c60000-0000-4000-8000-000000000010'$$,
  '42501', 'subsidy_purchase_rpc_required', 'owner cannot edit remarks directly');
SELECT lives_ok($$UPDATE public.transactions SET description = description, remarks = remarks WHERE id = 'c5c60000-0000-4000-8000-000000000010'$$,
  'owner no-op update still succeeds');
SELECT lives_ok($$UPDATE public.transactions SET updated_at = now() WHERE id = 'c5c60000-0000-4000-8000-000000000010'$$,
  'owner touching only updated_at still succeeds');

SELECT pg_temp.act('c5c00000-0000-4000-8000-000000000002');
SELECT throws_ok($$UPDATE public.transactions SET approval_status = 'approved', approved_by = auth.uid(), approved_at = now()
    WHERE id = 'c5c60000-0000-4000-8000-000000000010'$$,
  '42501', 'subsidy_purchase_rpc_required', '会計 cannot approve a linked purchase directly');
SELECT throws_ok($$UPDATE public.transactions SET approval_status = 'rejected', approved_by = auth.uid(), approved_at = now(),
    rejected_reason = 'x' WHERE id = 'c5c60000-0000-4000-8000-000000000010'$$,
  '42501', 'subsidy_purchase_rpc_required', '会計 cannot reject a linked purchase directly');
SELECT throws_ok($$UPDATE public.transactions SET financial_account_id = 'c5c70000-0000-4000-8000-000000000002'
    WHERE id = 'c5c60000-0000-4000-8000-000000000011'$$,
  '42501', 'subsidy_purchase_rpc_required', '会計 cannot change the wallet directly');
SELECT throws_ok($$UPDATE public.transactions SET approval_status = 'refunded' WHERE id = 'c5c60000-0000-4000-8000-000000000011'$$,
  '42501', 'subsidy_purchase_rpc_required', '会計 cannot reimburse a linked purchase directly');
SELECT throws_ok($$UPDATE public.transactions SET description = 'accounting edit' WHERE id = 'c5c60000-0000-4000-8000-000000000011'$$,
  '42501', 'subsidy_purchase_rpc_required', '会計 cannot edit the description directly');
SELECT throws_ok($$UPDATE public.transactions SET subsidy_purchase_revision = subsidy_purchase_revision + 1
    WHERE id = 'c5c60000-0000-4000-8000-000000000010'$$,
  '42501', NULL, '会計 cannot change the purchase revision directly');
SELECT lives_ok($$UPDATE public.transactions SET remarks = remarks WHERE id = 'c5c60000-0000-4000-8000-000000000011'$$,
  '会計 no-op update still succeeds');

SELECT pg_temp.act('c5c00000-0000-4000-8000-000000000003');
SELECT throws_ok($$UPDATE public.transactions SET approved_at = now() WHERE id = 'c5c60000-0000-4000-8000-000000000011'$$,
  '42501', 'subsidy_purchase_rpc_required', 'admin cannot correct the approval time directly');
SELECT throws_ok($$UPDATE public.transactions SET approved_by = auth.uid() WHERE id = 'c5c60000-0000-4000-8000-000000000011'$$,
  '42501', 'subsidy_purchase_rpc_required', 'admin cannot correct the approver directly');
SELECT throws_ok($$UPDATE public.transactions SET remarks = 'admin note' WHERE id = 'c5c60000-0000-4000-8000-000000000011'$$,
  '42501', 'subsidy_purchase_rpc_required', 'admin cannot edit remarks directly');
SELECT throws_ok($$UPDATE public.transactions SET financial_account_id = 'c5c70000-0000-4000-8000-000000000002'
    WHERE id = 'c5c60000-0000-4000-8000-000000000012'$$,
  '42501', 'subsidy_purchase_rpc_required', 'admin cannot change the wallet of a locked purchase directly');
RESET ROLE;
SELECT ok((SELECT t.description = 'PR5c tx 10' AND t.remarks IS NULL AND t.approval_status = 'pending' AND t.version = 1
    FROM pg_temp.tx('c5c60000-0000-4000-8000-000000000010') AS t),
  'refused writes and no-ops leave purchase 10 and its version untouched');
SELECT ok((SELECT t.financial_account_id = 'c5c70000-0000-4000-8000-000000000001' AND t.approval_status = 'approved'
      AND t.approved_by = 'c5c00000-0000-4000-8000-000000000002' AND t.approved_at = TIMESTAMPTZ '2097-06-02'
    FROM pg_temp.tx('c5c60000-0000-4000-8000-000000000011') AS t),
  'refused writes leave purchase 11 approval and wallet untouched');

-- ---------------------------------------------------------------------------
-- C. Unlinked transactions and grant rows keep their behaviour
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5c00000-0000-4000-8000-000000000001');
SELECT lives_ok($$UPDATE public.transactions SET description = 'edited 20', remarks = 'n', amount = -400
    WHERE id = 'c5c60000-0000-4000-8000-000000000020'$$,
  'unlinked: owner edits their pending expense');
SELECT pg_temp.act('c5c00000-0000-4000-8000-000000000002');
SELECT lives_ok($$UPDATE public.transactions SET approval_status = 'approved', approved_by = auth.uid(), approved_at = now(),
    financial_account_id = 'c5c70000-0000-4000-8000-000000000002'
    WHERE id = 'c5c60000-0000-4000-8000-000000000021'$$,
  'unlinked: 会計 approves with a wallet');
SELECT lives_ok($$UPDATE public.transactions SET remarks = 'grant note' WHERE id = 'c5c60000-0000-4000-8000-000000000014'$$,
  'grant rows stay under PR4 T5 (remarks editable)');
RESET ROLE;
SELECT ok((SELECT t.approval_status = 'approved' AND t.version = 2 FROM pg_temp.tx('c5c60000-0000-4000-8000-000000000021') AS t),
  'unlinked approval persisted with one version bump');

-- ---------------------------------------------------------------------------
-- D. Trusted maintenance is unaffected (PR4 T6/T7 still bind it)
-- ---------------------------------------------------------------------------
SELECT lives_ok($$UPDATE public.transactions SET remarks = 'maintenance' WHERE id = 'c5c60000-0000-4000-8000-000000000010'$$,
  'trusted owner session may maintain a linked purchase');
SELECT throws_ok($$UPDATE public.transactions SET amount = -2900 WHERE id = 'c5c60000-0000-4000-8000-000000000012'$$,
  '42501', 'transactions: linked subsidy transaction is locked', 'trusted callers remain bound by PR4 T6');
SET LOCAL ROLE service_role;
SELECT lives_ok($$UPDATE public.transactions SET remarks = 'service maintenance' WHERE id = 'c5c60000-0000-4000-8000-000000000010'$$,
  'service_role is a trusted caller, as in PR4');
RESET ROLE;
SELECT is(pg_temp.txv('c5c60000-0000-4000-8000-000000000010'), 3,
  'trusted maintenance still bumps the transaction version');

-- ---------------------------------------------------------------------------
-- E. The purchase RPCs keep working with the flag false
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5c00000-0000-4000-8000-000000000001');
SELECT is((public.update_linked_purchase('c5c60000-0000-4000-8000-000000000010', 3,
    '{"description":"[支援金] RPC edit"}', NULL,
    pg_temp.exp('c5c50000-0000-4000-8000-000000000001'), NULL) ->> 'transaction_version'), '4',
  'owner edits a pending linked purchase through update_linked_purchase');
SELECT is((public.delete_linked_purchase('c5c60000-0000-4000-8000-000000000013', 1,
    pg_temp.exp('c5c50000-0000-4000-8000-000000000001'), NULL) ->> 'approval_status'), 'pending',
  'owner deletes a pending linked purchase through delete_linked_purchase');
SELECT pg_temp.act('c5c00000-0000-4000-8000-000000000002');
SELECT is((public.decide_linked_purchase('c5c60000-0000-4000-8000-000000000010', 4, 'approve',
    'c5c70000-0000-4000-8000-000000000002', '[]', pg_temp.exp('c5c50000-0000-4000-8000-000000000001'), NULL)
    ->> 'approval_status'), 'approved',
  '会計 approves through decide_linked_purchase, choosing the wallet');
SELECT is((public.decide_linked_purchase('c5c60000-0000-4000-8000-000000000012', 1, 'refund',
    NULL, '[]', pg_temp.exp('c5c50000-0000-4000-8000-000000000002'), NULL)
    ->> 'approval_status'), 'refunded',
  'reimbursement of a purchase on a filed item still works through the RPC');
RESET ROLE;
SELECT ok((SELECT t.approval_status = 'approved' AND t.approved_by = 'c5c00000-0000-4000-8000-000000000002'
      AND t.financial_account_id = 'c5c70000-0000-4000-8000-000000000002' AND t.description = '[支援金] RPC edit'
    FROM pg_temp.tx('c5c60000-0000-4000-8000-000000000010') AS t),
  'RPC writes are persisted');
SELECT ok((SELECT t.deleted_at IS NOT NULL FROM pg_temp.tx('c5c60000-0000-4000-8000-000000000013') AS t),
  'RPC soft delete is persisted');

-- ---------------------------------------------------------------------------
-- F. update_own_subsidy_item: no item-level receipt on linked items
-- ---------------------------------------------------------------------------
-- #183: a JWT caller can attach a receipt path only when a real Storage object exists.
INSERT INTO storage.objects (bucket_id, name, owner, metadata) VALUES
  ('receipts', 'c5c00000-0000-4000-8000-000000000001/legacy.jpg', NULL,
   '{"mimetype":"image/jpeg","size":1}');
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c5c00000-0000-4000-8000-000000000001');
SELECT throws_ok($$SELECT public.update_own_subsidy_item('c5c50000-0000-4000-8000-000000000001', 'approved',
    '{"receipt_url":"c5c00000-0000-4000-8000-000000000001/new.jpg"}')$$,
  '42501', 'subsidy_linked_receipt_on_transaction', 'linked item: a new receipt is refused');
SELECT throws_ok($$SELECT public.update_own_subsidy_item('c5c50000-0000-4000-8000-000000000004', 'approved',
    '{"receipt_url":"c5c00000-0000-4000-8000-000000000001/item4.jpg"}')$$,
  '42501', 'subsidy_linked_receipt_on_transaction', 'linked item: a same-value receipt patch is refused');
SELECT throws_ok($$SELECT public.update_own_subsidy_item('c5c50000-0000-4000-8000-000000000004', 'approved',
    '{"receipt_url":null}')$$,
  '42501', 'subsidy_linked_receipt_on_transaction', 'linked item: clearing the receipt is refused');
SELECT throws_ok($$SELECT public.update_own_subsidy_item('c5c50000-0000-4000-8000-000000000004', 'approved',
    '{"receipt_url":"c5c00000-0000-4000-8000-000000000001/item4.jpg","remarks":"r"}')$$,
  '42501', 'subsidy_linked_receipt_on_transaction', 'linked item: a receipt key mixed with remarks is refused');
SELECT throws_ok($$SELECT public.update_own_subsidy_item('c5c50000-0000-4000-8000-000000000005', 'pending',
    '{"receipt_url":"c5c00000-0000-4000-8000-000000000001/new.jpg"}')$$,
  '42501', 'subsidy_linked_receipt_on_transaction', 'linked pending item: a receipt patch is refused');
SELECT is((public.update_own_subsidy_item('c5c50000-0000-4000-8000-000000000004', 'approved',
    '{"remarks":"linked remark"}') ->> 'new_receipt_url'), 'c5c00000-0000-4000-8000-000000000001/item4.jpg',
  'linked item: remarks stay editable and the item receipt is untouched');
SELECT is((public.update_own_subsidy_item('c5c50000-0000-4000-8000-000000000003', 'approved',
    '{"receipt_url":"c5c00000-0000-4000-8000-000000000001/legacy.jpg"}') ->> 'new_receipt_url'),
  'c5c00000-0000-4000-8000-000000000001/legacy.jpg',
  'legacy item: receipt patches keep working');
SELECT throws_ok($$SELECT public.update_own_subsidy_item('c5c50000-0000-4000-8000-000000000006', 'approved',
    '{"receipt_url":"c5c00000-0000-4000-8000-000000000001/new.jpg"}')$$,
  '42501', 'Subsidy item owner required', 'ownership is still checked before the linked rule');
SELECT throws_ok($$SELECT public.update_own_subsidy_item('c5c50000-0000-4000-8000-000000000003', 'approved',
    '{"receipt_url":"c5c00000-0000-4000-8000-000000000004/other.jpg"}')$$,
  '42501', 'Receipt path is outside caller prefix', 'legacy receipt path ownership is unchanged');
RESET ROLE;
SELECT ok((SELECT si.remarks = 'linked remark' AND si.receipt_url = 'c5c00000-0000-4000-8000-000000000001/item4.jpg'
    FROM public.subsidy_items AS si WHERE si.id = 'c5c50000-0000-4000-8000-000000000004'),
  'linked item keeps its receipt; only remarks changed');
SELECT ok((SELECT si.receipt_url IS NULL FROM public.subsidy_items AS si WHERE si.id = 'c5c50000-0000-4000-8000-000000000001'),
  'refused receipt patches persist nothing');

SELECT * FROM finish();
ROLLBACK;
