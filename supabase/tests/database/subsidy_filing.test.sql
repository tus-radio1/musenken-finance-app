-- pgTAP: Issue #90 PR6a. Filing lock and snapshot, filing freeze guard,
-- filing visibility and immutability, purchases after filing, and receipt
-- retention for snapshot receipt paths.
-- Spec: .claude/docs/plans/subsidy-pr6-spec.md sections 3.1-3.3, 4.6 and 9.1.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT no_plan();

CREATE FUNCTION pg_temp.act(p_user uuid, p_extra jsonb DEFAULT '{}'::jsonb)
RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims',
    (jsonb_build_object('sub', p_user, 'role', 'authenticated') || p_extra)::text, true);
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
CREATE FUNCTION pg_temp.filings(p_item uuid)
RETURNS bigint LANGUAGE sql SECURITY DEFINER AS $$
  SELECT count(*) FROM public.subsidy_item_filings AS f WHERE f.subsidy_item_id = p_item;
$$;
GRANT EXECUTE ON FUNCTION pg_temp.itemv(uuid), pg_temp.txv(uuid), pg_temp.exp(uuid[]),
  pg_temp.filings(uuid) TO authenticated;

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------
-- Users: 01 applicant A, 02 会計, 03 admin, 04 Tier 7 (+会計), 05 password-
-- pending 会計, 06 member of group G.
INSERT INTO auth.users (id, email)
SELECT ('c6000000-0000-4000-8000-0000000001' || lpad(n::text, 2, '0'))::uuid,
       'pr6-filing-' || n || '@example.test'
FROM generate_series(1, 6) AS n;
INSERT INTO public.profiles (id, name, student_number, grade)
SELECT u.id, 'PR6 filing ' || right(u.id::text, 2), '99611' || right(u.id::text, 2),
  CASE WHEN right(u.id::text, 2) = '04' THEN 7 ELSE 2 END
FROM auth.users AS u WHERE u.id::text LIKE 'c6000000-0000-4000-8000-0000000001%'
ON CONFLICT (id) DO NOTHING;
INSERT INTO public.accounting_groups (id, name, type) VALUES
  ('c6310000-0000-4000-8000-000000000001', 'PR6 filing group G', 'general');
INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('c6110000-0000-4000-8000-000000000001', 'PR6 filing member', 'general', 'c6310000-0000-4000-8000-000000000001'),
  ('c6110000-0000-4000-8000-000000000002', '会計', 'accounting', NULL),
  ('c6110000-0000-4000-8000-000000000003', 'PR6 filing admin', 'admin', NULL),
  ('c6110000-0000-4000-8000-000000000004', '仮部員', 'general', NULL);
INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('c6000000-0000-4000-8000-000000000101', 'c6110000-0000-4000-8000-000000000001'),
  ('c6000000-0000-4000-8000-000000000102', 'c6110000-0000-4000-8000-000000000002'),
  ('c6000000-0000-4000-8000-000000000103', 'c6110000-0000-4000-8000-000000000003'),
  ('c6000000-0000-4000-8000-000000000104', 'c6110000-0000-4000-8000-000000000002'),
  ('c6000000-0000-4000-8000-000000000104', 'c6110000-0000-4000-8000-000000000004'),
  ('c6000000-0000-4000-8000-000000000105', 'c6110000-0000-4000-8000-000000000002'),
  ('c6000000-0000-4000-8000-000000000106', 'c6110000-0000-4000-8000-000000000001');

UPDATE public.fiscal_years SET is_current = false WHERE is_current;
INSERT INTO public.fiscal_years (year, start_date, end_date, is_current) VALUES
  (2092, DATE '2092-04-01', DATE '2093-03-31', true);
INSERT INTO public.financial_accounts (id, name, type, is_active, display_order) VALUES
  ('c6710000-0000-4000-8000-000000000001', 'PR6 filing cash', 'cash', true, -2100);

-- F1 approved (partial purchases), F2 receipt_received (full), F3 Tier 7
-- applicant receipt_received, F4 legacy receipt_received.
INSERT INTO public.subsidy_items (
  id, category, term, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, approved_amount, actual_amount, receipt_url, justification,
  status, ledger_mode, remarks
)
SELECT ('c6510000-0000-4000-8000-00000000000' || v.n)::uuid,
  'activity', 1, 'equipment', 'c6310000-0000-4000-8000-000000000001', v.applicant::uuid, 2092,
  'PR6 filing item ' || v.n, 10000, 8000, v.actual, v.receipt, 'r',
  v.status::public.subsidy_status, v.mode, 'original remarks'
FROM (VALUES
  (1, 'c6000000-0000-4000-8000-000000000101', 'approved', 'linked', 0, NULL),
  (2, 'c6000000-0000-4000-8000-000000000101', 'receipt_received', 'linked', 0, NULL),
  (3, 'c6000000-0000-4000-8000-000000000104', 'receipt_received', 'linked', 0, NULL),
  (4, 'c6000000-0000-4000-8000-000000000101', 'receipt_received', 'legacy_virtual', 9000, 'legacy.png')
) AS v(n, applicant, status, mode, actual, receipt);

INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, transaction_kind, approval_status, created_by,
  approved_by, approved_at, receipt_url, deleted_at
)
SELECT ('c6610000-0000-4000-8000-0000000000' || v.n)::uuid,
  DATE '2092-05-01', v.amount, 'PR6 filing tx ' || v.n, 'c6310000-0000-4000-8000-000000000001', 2092,
  'c6710000-0000-4000-8000-000000000001', 'expense', v.status::public.approval_status, v.creator::uuid,
  'c6000000-0000-4000-8000-000000000102', now(), v.receipt, CASE WHEN v.deleted THEN now() END
FROM (VALUES
  ('11', -7000, 'approved', 'c6000000-0000-4000-8000-000000000101', 'c6000000-0000-4000-8000-000000000101/f11.jpg', false),
  ('12', -1000, 'rejected', 'c6000000-0000-4000-8000-000000000101', 'c6000000-0000-4000-8000-000000000101/f12.jpg', false),
  ('13', -3000, 'approved', 'c6000000-0000-4000-8000-000000000101', 'c6000000-0000-4000-8000-000000000101/f13.jpg', true),
  ('21', -10000, 'approved', 'c6000000-0000-4000-8000-000000000101', 'c6000000-0000-4000-8000-000000000101/f21.jpg', false),
  ('31', -10000, 'approved', 'c6000000-0000-4000-8000-000000000104', 'c6000000-0000-4000-8000-000000000104/f31.jpg', false)
) AS v(n, amount, status, creator, receipt, deleted);
INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
SELECT ('c6510000-0000-4000-8000-00000000000' || v.item)::uuid,
  ('c6610000-0000-4000-8000-0000000000' || v.tx)::uuid, 'purchase', v.amount,
  'c6000000-0000-4000-8000-000000000102'
FROM (VALUES ('1', '11', 7000), ('1', '12', 1000), ('1', '13', 3000), ('2', '21', 10000), ('3', '31', 10000))
  AS v(item, tx, amount);
SET CONSTRAINTS ALL IMMEDIATE;

-- ---------------------------------------------------------------------------
-- A. Catalog: filings table, policies, triggers, privileges
-- ---------------------------------------------------------------------------
SELECT has_table('public', 'subsidy_item_filings', 'filings table exists');
SELECT ok((SELECT c.relrowsecurity FROM pg_catalog.pg_class AS c WHERE c.oid = 'public.subsidy_item_filings'::regclass),
  'RLS is enabled on filings');
SELECT is((SELECT pg_catalog.pg_get_userbyid(c.relowner) FROM pg_catalog.pg_class AS c
           WHERE c.oid = 'public.subsidy_item_filings'::regclass), 'postgres', 'filings are owned by postgres');
SELECT ok(
  has_table_privilege('authenticated', 'public.subsidy_item_filings', 'SELECT')
  AND NOT has_table_privilege('authenticated', 'public.subsidy_item_filings', 'INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
  AND has_table_privilege('service_role', 'public.subsidy_item_filings', 'SELECT')
  AND NOT has_table_privilege('service_role', 'public.subsidy_item_filings', 'INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
  AND NOT has_table_privilege('anon', 'public.subsidy_item_filings', 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER'),
  'filings: SELECT only for authenticated and service_role, nothing for anon'
);
SELECT policies_are('public', 'subsidy_item_filings',
  ARRAY['subsidy_item_filings_select', 'visibility_subsidy_item_filings_select',
        'temp_password_gate_subsidy_item_filings'],
  'filings carry the select policy plus the restrictive visibility and password gates');
SELECT is(
  (SELECT pg_catalog.string_agg(t.tgname, ',' ORDER BY t.tgname) FROM pg_catalog.pg_trigger AS t
   WHERE t.tgrelid = 'public.subsidy_item_filings'::regclass AND NOT t.tgisinternal),
  'subsidy_item_filings_immutable,subsidy_item_filings_no_truncate', 'filings carry only the immutability triggers');
SELECT ok(EXISTS (SELECT 1 FROM pg_catalog.pg_trigger AS t
  WHERE t.tgrelid = 'public.subsidy_items'::regclass AND t.tgname = 'guard_subsidy_items_filing_freeze'),
  'subsidy_items carries the filing freeze guard');
SELECT is(
  (SELECT confdeltype::text FROM pg_catalog.pg_constraint
   WHERE conrelid = 'public.subsidy_item_filings'::regclass AND contype = 'f'
     AND confrelid = 'public.subsidy_items'::regclass),
  'r', 'filings reference items ON DELETE RESTRICT');
SELECT col_is_unique('public', 'subsidy_item_filings', ARRAY['subsidy_item_id', 'filing_no'], 'filing numbers are unique per item');
SELECT col_is_unique('public', 'subsidy_item_filings', ARRAY['operation_id'], 'operation ids are unique');

-- ---------------------------------------------------------------------------
-- B. Filing: V -> C (partial), dry-run C -> S, C -> S
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000102');
SELECT is((pg_temp.st('c6510000-0000-4000-8000-000000000001', 'receipt_received', NULL, false, true) ->> 'applied'),
  'true', 'F1 V to C with the partial acknowledgement');
CREATE TEMP TABLE pr6_pre_filing ON COMMIT DROP AS
SELECT si.version, (SELECT count(*) FROM public.audit_logs WHERE record_id = si.id::text) AS audits
FROM public.subsidy_items AS si WHERE si.id = 'c6510000-0000-4000-8000-000000000001';
SELECT is((pg_temp.st('c6510000-0000-4000-8000-000000000001', 'receipt_submitted', NULL, true) -> 'effects' ->> 'filing_snapshot'),
  'created', 'filing preview announces the snapshot');
SELECT ok(
  pg_temp.filings('c6510000-0000-4000-8000-000000000001') = 0
  AND pg_temp.itemv('c6510000-0000-4000-8000-000000000001') = (SELECT version FROM pr6_pre_filing)
  AND (SELECT count(*) FROM public.audit_logs WHERE record_id = 'c6510000-0000-4000-8000-000000000001') = (SELECT audits FROM pr6_pre_filing)
  AND NOT (SELECT filing_locked FROM public.subsidy_items WHERE id = 'c6510000-0000-4000-8000-000000000001'),
  'filing dry-run writes no filing, lock, version or audit');
SELECT is((pg_temp.st('c6510000-0000-4000-8000-000000000001', 'receipt_submitted', '支援課へ提出', false) ->> 'applied'),
  'true', 'F1 C to S executes (no new acknowledgement needed)');
RESET ROLE;

SELECT is((SELECT status::text || '/' || filing_locked::text || '/' || version::text FROM public.subsidy_items
           WHERE id = 'c6510000-0000-4000-8000-000000000001'),
  'receipt_submitted/true/' || ((SELECT version FROM pr6_pre_filing) + 1)::text,
  'filing sets the lock with exactly one version bump');
SELECT is(pg_temp.filings('c6510000-0000-4000-8000-000000000001'), 1::bigint, 'one filing row');
SELECT ok(
  (SELECT f.filing_no = 1
      AND f.item_version = (SELECT version FROM public.subsidy_items WHERE id = f.subsidy_item_id)
      AND f.from_status = 'receipt_received'
      AND f.filed_by = 'c6000000-0000-4000-8000-000000000102'
      AND f.reason = '支援課へ提出'
      AND f.snapshot_sha256 = pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(f.snapshot::text, 'UTF8')), 'hex')
      AND f.receipt_paths = ARRAY['c6000000-0000-4000-8000-000000000101/f11.jpg']
      AND f.snapshot -> 'previous_filing_id' = 'null'::jsonb
   FROM public.subsidy_item_filings AS f WHERE f.subsidy_item_id = 'c6510000-0000-4000-8000-000000000001'),
  'filing row: number, item version, source, actor, reason, hash, receipt paths');
SELECT is(
  (SELECT pg_catalog.jsonb_path_query_array(f.snapshot, '$.purchases[*].transaction_id')
   FROM public.subsidy_item_filings AS f WHERE f.subsidy_item_id = 'c6510000-0000-4000-8000-000000000001'),
  '["c6610000-0000-4000-8000-000000000011"]'::jsonb, 'snapshot excludes rejected and deleted purchases');
SELECT is(
  (SELECT f.snapshot -> 'totals' FROM public.subsidy_item_filings AS f
   WHERE f.subsidy_item_id = 'c6510000-0000-4000-8000-000000000001'),
  '{"confirmed_purchase_total":7000,"requested_amount":10000,"approved_amount":8000,"partial_purchase":true,"partial_purchase_confirmed":true}'::jsonb,
  'snapshot totals: C to S carries the acknowledgement given at entry into C');
SELECT is(
  (SELECT (f.snapshot -> 'purchases' -> 0) - 'approved_at' FROM public.subsidy_item_filings AS f
   WHERE f.subsidy_item_id = 'c6510000-0000-4000-8000-000000000001'),
  '{"transaction_id":"c6610000-0000-4000-8000-000000000011","transaction_version":1,"date":"2092-05-01","fiscal_year_id":2092,"amount":7000,"description":"PR6 filing tx 11","receipt_url":"c6000000-0000-4000-8000-000000000101/f11.jpg","approval_status":"approved","approved_by":"c6000000-0000-4000-8000-000000000102","created_by":"c6000000-0000-4000-8000-000000000101","financial_account_id":"c6710000-0000-4000-8000-000000000001","allocated_amount":7000,"actual_quantity":null,"actual_unit_price":null,"purchase_note":null}'::jsonb,
  'snapshot purchase row carries the full receipt record');
SELECT is(
  (SELECT f.snapshot -> 'item' ->> 'status_before' || '/' || (f.snapshot ->> 'schema_version')
   FROM public.subsidy_item_filings AS f WHERE f.subsidy_item_id = 'c6510000-0000-4000-8000-000000000001'),
  'receipt_received/1', 'snapshot item block records the status before filing');
SELECT ok(
  (SELECT a.operation_id = f.operation_id
      AND a.new_data -> '_rpc' ->> 'filing_id' = f.id::text
      AND a.new_data -> '_rpc' ->> 'filing_no' = '1'
      AND a.new_data -> '_rpc' ->> 'snapshot_sha256' = f.snapshot_sha256
      AND a.new_data ->> 'filing_locked' = 'true'
      AND a.old_data ->> 'filing_locked' = 'false'
   FROM public.subsidy_item_filings AS f
   JOIN public.audit_logs AS a ON a.record_id = f.subsidy_item_id::text AND a.source = 'db_rpc'
     AND a.new_data ->> 'status' = 'receipt_submitted'
   WHERE f.subsidy_item_id = 'c6510000-0000-4000-8000-000000000001'),
  'the filing and its db_rpc audit row share the operation id');

-- Second filing after S -> C -> S.
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000102');
SELECT is((pg_temp.st('c6510000-0000-4000-8000-000000000001', 'receipt_received', '追加確認', true) -> 'blockers' -> 0 ->> 'code'),
  'subsidy_purchase_partial_confirmation_required', 'S to C must acknowledge the partial purchase again');
SELECT is((pg_temp.st('c6510000-0000-4000-8000-000000000001', 'receipt_received', '追加確認', false, true) -> 'warnings'),
  '["linked_purchases_preserved","partial_purchase","filing_lock_retained"]'::jsonb, 'S to C keeps the lock');
SELECT is((pg_temp.st('c6510000-0000-4000-8000-000000000001', 'receipt_submitted', '再提出', false) -> 'warnings'),
  '["linked_purchases_preserved","partial_purchase","filing_snapshot_recorded"]'::jsonb,
  'refiling a locked item records a snapshot without setting the lock again');
RESET ROLE;
SELECT ok(
  (SELECT f2.filing_no = 2 AND (f2.snapshot ->> 'previous_filing_id')::uuid = f1.id
   FROM public.subsidy_item_filings AS f1
   JOIN public.subsidy_item_filings AS f2 ON f2.subsidy_item_id = f1.subsidy_item_id AND f2.filing_no = 2
   WHERE f1.subsidy_item_id = 'c6510000-0000-4000-8000-000000000001' AND f1.filing_no = 1),
  'the second filing gets filing_no 2 and points at the first');

-- S -> V keeps the lock (warn); the item stays frozen.
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000102');
SELECT is((pg_temp.st('c6510000-0000-4000-8000-000000000001', 'approved', '差し戻し', false) ->> 'class'),
  'warn', 'S to V is warn');
SELECT throws_ok(
  $$SELECT pg_temp.st('c6510000-0000-4000-8000-000000000001', 'accounting_received', '戻す', false)$$,
  '42501', 'subsidy_transition_consult_required', 'a filed item cannot move back before approval (O2)');
RESET ROLE;
SELECT is((SELECT status::text || '/' || filing_locked::text FROM public.subsidy_items
           WHERE id = 'c6510000-0000-4000-8000-000000000001'),
  'approved/true', 'the filing lock survives the move back to approved');

-- Forced audit failure rolls back the lock and the filing.
CREATE FUNCTION pg_temp.fail_status_audit() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.source = 'db_rpc' AND NEW.new_data -> '_rpc' ->> 'name' = 'set_subsidy_status' THEN
    RAISE EXCEPTION 'forced audit failure';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER pr6_fail_audit BEFORE INSERT ON public.audit_logs
  FOR EACH ROW EXECUTE FUNCTION pg_temp.fail_status_audit();
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000102');
SELECT throws_ok(
  $$SELECT pg_temp.st('c6510000-0000-4000-8000-000000000002', 'receipt_submitted', NULL, false)$$,
  'P0001', 'forced audit failure', 'an audit failure aborts the filing');
RESET ROLE;
DROP TRIGGER pr6_fail_audit ON public.audit_logs;
SELECT ok(
  (SELECT status = 'receipt_received' AND NOT filing_locked AND version = 1
   FROM public.subsidy_items WHERE id = 'c6510000-0000-4000-8000-000000000002')
  AND pg_temp.filings('c6510000-0000-4000-8000-000000000002') = 0,
  'audit failure leaves no lock, filing or version change');
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000102');
SELECT is((pg_temp.st('c6510000-0000-4000-8000-000000000002', 'receipt_submitted', NULL, false) ->> 'applied'),
  'true', 'the retry files F2');
SELECT is((pg_temp.st('c6510000-0000-4000-8000-000000000003', 'receipt_submitted', NULL, false) ->> 'applied'),
  'true', 'F3 (Tier 7 applicant) is filed by 会計');
-- Legacy filing never sets the lock (PR2) and writes no filing row.
SELECT is((pg_temp.st('c6510000-0000-4000-8000-000000000004', 'receipt_submitted', NULL, false) ->> 'applied'),
  'true', 'legacy C to S executes');
RESET ROLE;
SELECT ok(
  (SELECT NOT filing_locked FROM public.subsidy_items WHERE id = 'c6510000-0000-4000-8000-000000000004')
  AND pg_temp.filings('c6510000-0000-4000-8000-000000000004') = 0,
  'legacy filing sets no lock and records no snapshot');

-- ---------------------------------------------------------------------------
-- C. Freeze guard (F1 is filed and back at approved)
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000102');
SELECT throws_ok(
  pg_catalog.format('UPDATE public.subsidy_items SET %I = %s WHERE id = %L', v.col, v.val,
    'c6510000-0000-4000-8000-000000000001'),
  '42501', 'subsidy_item_filing_locked', '会計 cannot change frozen column ' || v.col)
FROM (VALUES
  ('deleted_at', 'now()'), ('accounting_group_id', 'gen_random_uuid()'),
  ('applicant_id', '''c6000000-0000-4000-8000-000000000106'''), ('fiscal_year_id', '2091'),
  ('requested_amount', '9999'), ('approved_amount', '7999'), ('actual_amount', '1'),
  ('receipt_url', '''x/y.jpg'''), ('evidence_url', '''x/z.jpg'''), ('name', '''renamed'''),
  ('category', '''league'''), ('term', '2'), ('expense_type', '''travel'''),
  ('income_type', '''income'''), ('date', '''2092-06-01'''), ('receipt_date', '''2092-06-01'''),
  ('justification', '''changed'''), ('usage_period', '''changed'''), ('created_at', 'now() - interval ''1 day'''),
  ('ledger_mode', '''legacy_virtual''')
) AS v(col, val);
SELECT lives_ok(
  $$UPDATE public.subsidy_items SET remarks = '備考は変更できる' WHERE id = 'c6510000-0000-4000-8000-000000000001'$$,
  '会計 may still change 備考 of a filed item');
SELECT lives_ok(
  $$UPDATE public.subsidy_items SET name = name, requested_amount = requested_amount
    WHERE id = 'c6510000-0000-4000-8000-000000000001'$$,
  'an update that repeats the frozen values passes');
SELECT throws_ok(
  $$SELECT public.soft_delete_subsidy_item('c6510000-0000-4000-8000-000000000001')$$,
  '42501', 'subsidy_item_filing_locked', 'a filed item cannot be soft-deleted');
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000103');
SELECT throws_ok(
  $$UPDATE public.subsidy_items SET requested_amount = 1 WHERE id = 'c6510000-0000-4000-8000-000000000001'$$,
  '42501', 'subsidy_item_filing_locked', 'admin cannot change a frozen column');
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000101');
SELECT is(
  (public.update_own_subsidy_item('c6510000-0000-4000-8000-000000000001', 'approved',
     '{"remarks":"申請者の備考"}'::jsonb) ->> 'id'),
  'c6510000-0000-4000-8000-000000000001', 'the applicant keeps 備考 edits on a filed item');
RESET ROLE;
SET LOCAL ROLE service_role;
SELECT throws_ok(
  $$UPDATE public.subsidy_items SET name = 'service' WHERE id = 'c6510000-0000-4000-8000-000000000001'$$,
  '42501', 'subsidy_item_filing_locked', 'service_role cannot change a frozen column');
RESET ROLE;
SELECT throws_ok(
  $$UPDATE public.subsidy_items SET justification = 'owner' WHERE id = 'c6510000-0000-4000-8000-000000000001'$$,
  '42501', 'subsidy_item_filing_locked', 'the table owner cannot change a frozen column');
SELECT throws_ok(
  $$UPDATE public.subsidy_items SET filing_locked = false WHERE id = 'c6510000-0000-4000-8000-000000000001'$$,
  '42501', 'subsidy_items: filing lock cannot be cleared', 'S5 still refuses clearing the lock');
SELECT throws_ok(
  $$DELETE FROM public.subsidy_items WHERE id = 'c6510000-0000-4000-8000-000000000001'$$,
  '23503', NULL, 'a filed item with filings cannot be hard-deleted');
SELECT is((SELECT remarks FROM public.subsidy_items WHERE id = 'c6510000-0000-4000-8000-000000000001'),
  '申請者の備考', 'remarks changes persisted');

-- ---------------------------------------------------------------------------
-- D. Purchases after filing: frozen except reimbursement (T6/T7)
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000102');
SELECT throws_ok(
  $$SELECT public.update_linked_purchase('c6610000-0000-4000-8000-000000000011',
      pg_temp.txv('c6610000-0000-4000-8000-000000000011'), '{"remarks":"x"}'::jsonb, NULL,
      pg_temp.exp('c6510000-0000-4000-8000-000000000001'), '修正')$$,
  '42501', 'subsidy_purchase_locked', 'PR5 purchase edits are refused after filing');
SELECT throws_ok(
  $$UPDATE public.transactions SET amount = -6000 WHERE id = 'c6610000-0000-4000-8000-000000000011'$$,
  '42501', NULL, 'Data API core edits of a filed purchase are refused');
SELECT is((public.decide_linked_purchase('c6610000-0000-4000-8000-000000000011',
    pg_temp.txv('c6610000-0000-4000-8000-000000000011'), 'refund', NULL, '[]'::jsonb,
    pg_temp.exp('c6510000-0000-4000-8000-000000000001'), NULL) ->> 'approval_status'),
  'refunded', 'reimbursement approved -> refunded stays allowed after filing (T7)');
RESET ROLE;
SELECT throws_ok(
  $$UPDATE public.transactions SET amount = -6500 WHERE id = 'c6610000-0000-4000-8000-000000000011'$$,
  '42501', 'transactions: linked subsidy transaction is locked', 'trusted core edits of a filed purchase are refused (T6)');

-- ---------------------------------------------------------------------------
-- E. Visibility of filings (manager-only)
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000102');
SELECT is((SELECT count(*) FROM public.subsidy_item_filings WHERE subsidy_item_id::text LIKE 'c6510000-%'),
  4::bigint, '会計 reads every filing');
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000103');
SELECT is((SELECT count(*) FROM public.subsidy_item_filings WHERE subsidy_item_id::text LIKE 'c6510000-%'),
  4::bigint, 'admin reads every filing');
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000101');
SELECT is((SELECT count(*) FROM public.subsidy_item_filings), 0::bigint, 'the applicant of a filed item reads no filing');
SELECT is((SELECT count(*) FROM public.subsidy_items WHERE id = 'c6510000-0000-4000-8000-000000000001' AND filing_locked),
  1::bigint, 'the applicant sees the filed state through the item row');
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000106');
SELECT is((SELECT count(*) FROM public.subsidy_item_filings), 0::bigint, 'a group member reads no filing');
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000104');
SELECT is((SELECT count(*) FROM public.subsidy_item_filings), 0::bigint, 'Tier 7 (with the 会計 role, own filed item) reads no filing');
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000105', '{"app_metadata":{"must_change_password":true}}');
SELECT is((SELECT count(*) FROM public.subsidy_item_filings), 0::bigint, 'a password-pending 会計 reads no filing');
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000102');
SELECT throws_ok(
  $$UPDATE public.subsidy_item_filings SET reason = 'x'$$,
  '42501', NULL, '会計 has no UPDATE privilege on filings');
RESET ROLE;
SET LOCAL ROLE anon;
SELECT throws_ok($$SELECT count(*) FROM public.subsidy_item_filings$$, '42501', NULL, 'anon cannot read filings');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- F. Immutability (every caller, owner included)
-- ---------------------------------------------------------------------------
SELECT throws_ok(
  $$UPDATE public.subsidy_item_filings SET reason = 'rewritten' WHERE subsidy_item_id = 'c6510000-0000-4000-8000-000000000001'$$,
  '42501', 'subsidy_filing_immutable', 'the owner cannot update a filing');
SELECT throws_ok(
  $$DELETE FROM public.subsidy_item_filings WHERE subsidy_item_id = 'c6510000-0000-4000-8000-000000000001'$$,
  '42501', 'subsidy_filing_immutable', 'the owner cannot delete a filing');
SELECT throws_ok($$TRUNCATE public.subsidy_item_filings$$,
  '42501', 'subsidy_filing_immutable', 'filings cannot be truncated');
SET LOCAL ROLE service_role;
SELECT throws_ok($$DELETE FROM public.subsidy_item_filings$$, '42501', NULL, 'service_role cannot delete filings');

-- ---------------------------------------------------------------------------
-- G. Receipt retention
-- ---------------------------------------------------------------------------
SELECT ok(
  (SELECT count(*) >= 4 AND bool_and(receipt_paths IS NOT NULL)
   FROM (SELECT id, receipt_paths FROM public.subsidy_item_filings) AS f),
  'service_role can page filings (id, receipt_paths) for the receipt cleanup');
RESET ROLE;
-- A path referenced only by a filing (crafted trusted insert).
INSERT INTO public.subsidy_item_filings (
  subsidy_item_id, filing_no, item_version, from_status, filed_by, snapshot, snapshot_sha256,
  receipt_paths, operation_id
) VALUES (
  'c6510000-0000-4000-8000-000000000002', 99, 1, 'receipt_received', 'c6000000-0000-4000-8000-000000000102',
  '{"schema_version":1}'::jsonb,
  pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to('{"schema_version": 1}', 'UTF8')), 'hex'),
  ARRAY['c6000000-0000-4000-8000-000000000101/only-in-filing.jpg'], gen_random_uuid()
);
SET LOCAL ROLE service_role;
SELECT ok(
  NOT public.claim_receipt_cleanup('c6000000-0000-4000-8000-000000000101/only-in-filing.jpg',
    'c6000000-0000-4000-8000-000000000101'),
  'a path referenced only by a filing cannot be claimed for cleanup');
SELECT ok(
  NOT public.claim_receipt_cleanup('c6000000-0000-4000-8000-000000000101/f11.jpg',
    'c6000000-0000-4000-8000-000000000101'),
  'a filed purchase receipt cannot be claimed');
SELECT ok(
  public.claim_receipt_cleanup('c6000000-0000-4000-8000-000000000101/abandoned.jpg',
    'c6000000-0000-4000-8000-000000000101'),
  'an unreferenced caller-owned receipt is still claimable while filings exist');
RESET ROLE;
SELECT ok(
  pg_catalog.strpos(pg_catalog.pg_get_functiondef('public.claim_receipt_cleanup(text,uuid)'::regprocedure),
    'subsidy_item_filings') > 0
  AND (SELECT p.prosecdef AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
       FROM pg_catalog.pg_proc AS p WHERE p.oid = 'public.claim_receipt_cleanup(text,uuid)'::regprocedure)
  AND has_function_privilege('service_role', 'public.claim_receipt_cleanup(text,uuid)', 'EXECUTE')
  AND NOT has_function_privilege('authenticated', 'public.claim_receipt_cleanup(text,uuid)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.claim_receipt_cleanup(text,uuid)', 'EXECUTE'),
  'claim_receipt_cleanup checks filings and keeps its owner and service_role-only ACL');

SELECT * FROM finish();
ROLLBACK;
