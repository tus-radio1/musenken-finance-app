-- pgTAP: Issue #90 PR8 stage 8a. convert_subsidy_to_linked, the conversion
-- record and its helpers. Spec: .claude/docs/plans/subsidy-pr8-spec.md
-- section 11.1 (items 1-16 and 18; the inventory, item 17, has its own file).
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
CREATE FUNCTION pg_temp.iv(p_id uuid)
RETURNS integer LANGUAGE sql SECURITY DEFINER AS $$
  SELECT COALESCE((SELECT si.version FROM public.subsidy_items AS si WHERE si.id = p_id), 1);
$$;
CREATE FUNCTION pg_temp.ist(p_id uuid)
RETURNS public.subsidy_status LANGUAGE sql SECURITY DEFINER AS $$
  SELECT COALESCE((SELECT si.status FROM public.subsidy_items AS si WHERE si.id = p_id),
    'pending'::public.subsidy_status);
$$;
CREATE FUNCTION pg_temp.txv(p_id uuid)
RETURNS integer LANGUAGE sql SECURITY DEFINER AS $$
  SELECT COALESCE((SELECT t.version FROM public.transactions AS t WHERE t.id = p_id), 1);
$$;
CREATE FUNCTION pg_temp.exp(VARIADIC p_ids uuid[])
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object('id', si.id, 'status', si.status, 'version', si.version)
    ORDER BY si.id), '[]'::jsonb)
  FROM public.subsidy_items AS si WHERE si.id = ANY (p_ids);
$$;
-- The §4.1 report delta, computed independently of the migration helpers.
CREATE FUNCTION pg_temp.edelta(p_id uuid)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT jsonb_build_object(
    'fiscal_year_id', si.fiscal_year_id,
    'accounting_group_id', si.accounting_group_id,
    'expenses', CASE WHEN si.ledger_mode = 'legacy_virtual'
        AND si.status IN ('approved','receipt_received','receipt_submitted','paid','unexecuted')
        AND COALESCE(si.actual_amount, 0) > 0 THEN -si.actual_amount ELSE 0 END,
    'pending', 0,
    'income', CASE WHEN si.ledger_mode = 'legacy_virtual'
        AND si.status IN ('approved','receipt_received','receipt_submitted','paid')
        AND COALESCE(si.approved_amount, 0) > 0 THEN -si.approved_amount ELSE 0 END)
  FROM public.subsidy_items AS si WHERE si.id = p_id;
$$;
CREATE FUNCTION pg_temp.tx(p_tx uuid, p_alloc integer)
RETURNS jsonb LANGUAGE sql AS $$
  SELECT jsonb_build_object('transaction_id', p_tx, 'expected_version', pg_temp.txv(p_tx),
    'allocated_amount', p_alloc);
$$;
-- Calls the RPC with the item's current status and version. Execution sends
-- the independently computed delta unless one is given.
CREATE FUNCTION pg_temp.conv(
  p_id uuid, p_txs jsonb DEFAULT '[]'::jsonb, p_dry boolean DEFAULT true,
  p_delta jsonb DEFAULT NULL, p_reason text DEFAULT '今年度の申請を新しい管理方式へ移行'
)
RETURNS jsonb LANGUAGE sql AS $$
  SELECT public.convert_subsidy_to_linked(p_id, pg_temp.ist(p_id), pg_temp.iv(p_id), p_txs,
    CASE WHEN p_dry THEN p_delta ELSE COALESCE(p_delta, pg_temp.edelta(p_id)) END,
    p_reason, p_dry);
$$;
CREATE FUNCTION pg_temp.codes(p_result jsonb)
RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE(string_agg(b.value ->> 'code', ',' ORDER BY b.ordinality), '')
  FROM jsonb_array_elements(p_result -> 'blockers') WITH ORDINALITY AS b(value, ordinality);
$$;
CREATE FUNCTION pg_temp.row_count(p_sql text)
RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE v_rows bigint;
BEGIN
  EXECUTE p_sql;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  RETURN v_rows;
END;
$$;
-- Business state fingerprint used by the "writes nothing" assertions.
CREATE FUNCTION pg_temp.state()
RETURNS text LANGUAGE sql SECURITY DEFINER AS $$
  SELECT md5(concat_ws('|',
    (SELECT string_agg(si.id || ':' || si.version || ':' || si.ledger_mode, ',' ORDER BY si.id)
       FROM public.subsidy_items AS si WHERE si.id::text LIKE 'd85%'),
    (SELECT string_agg(t.id || ':' || t.version, ',' ORDER BY t.id)
       FROM public.transactions AS t WHERE t.id::text LIKE 'd86%'),
    (SELECT count(*) FROM public.subsidy_item_links),
    (SELECT count(*) FROM public.subsidy_item_conversions),
    (SELECT count(*) FROM public.audit_logs)));
$$;
GRANT EXECUTE ON FUNCTION pg_temp.act(uuid, jsonb), pg_temp.iv(uuid), pg_temp.ist(uuid),
  pg_temp.txv(uuid), pg_temp.exp(uuid[]), pg_temp.edelta(uuid), pg_temp.tx(uuid, integer),
  pg_temp.conv(uuid, jsonb, boolean, jsonb, text), pg_temp.codes(jsonb),
  pg_temp.row_count(text), pg_temp.state()
  TO authenticated, anon, service_role;

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------
-- Users: 01 applicant, 02 会計, 03 admin, 04 Tier 7 + 会計, 05 Tier 7 only,
-- 06 password pending + 会計, 07 deleted profile + 会計.
INSERT INTO auth.users (id, email)
SELECT ('d8000000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid,
       'pr8-user-' || n || '@example.test'
FROM generate_series(1, 7) AS n;
INSERT INTO public.profiles (id, name, student_number, grade)
SELECT u.id, 'PR8 ' || right(u.id::text, 2), '99800' || right(u.id::text, 2), 2
FROM auth.users AS u WHERE u.id::text LIKE 'd8000000-0000-4000-8000-%'
ON CONFLICT (id) DO NOTHING;
UPDATE public.profiles SET deleted_at = now() WHERE id = 'd8000000-0000-4000-8000-000000000007';
INSERT INTO public.user_roles (user_id, role_id)
SELECT u.user_id::uuid, r.id
FROM (VALUES
  ('d8000000-0000-4000-8000-000000000002', '会計'),
  ('d8000000-0000-4000-8000-000000000004', '会計'),
  ('d8000000-0000-4000-8000-000000000004', '仮部員'),
  ('d8000000-0000-4000-8000-000000000005', '仮部員'),
  ('d8000000-0000-4000-8000-000000000006', '会計'),
  ('d8000000-0000-4000-8000-000000000007', '会計')
) AS u(user_id, role_name)
JOIN LATERAL (SELECT ro.id FROM public.roles AS ro WHERE ro.name = u.role_name ORDER BY ro.id LIMIT 1) AS r ON true;
INSERT INTO public.user_roles (user_id, role_id)
SELECT 'd8000000-0000-4000-8000-000000000003', r.id
FROM public.roles AS r WHERE r.type = 'admin' ORDER BY r.id LIMIT 1;

INSERT INTO public.accounting_groups (id, name, type) VALUES
  ('d8300000-0000-4000-8000-000000000001', 'PR8 group G', 'general'),
  ('d8300000-0000-4000-8000-000000000002', 'PR8 group G2', 'general');
INSERT INTO public.financial_accounts (id, name, type, is_active, display_order) VALUES
  ('d8700000-0000-4000-8000-000000000001', 'PR8 cash', 'cash', true, -9800),
  ('d8700000-0000-4000-8000-000000000002', 'PR8 bank', 'bank', true, -9799);

UPDATE public.fiscal_years SET is_current = false WHERE is_current;
INSERT INTO public.fiscal_years (year, start_date, end_date, is_current) VALUES
  (2096, DATE '2096-04-01', DATE '2097-03-31', false),
  (2097, DATE '2097-04-01', DATE '2098-03-31', true);

-- Items: group G, applicant 01, requested 12000, FY 2097, legacy unless noted.
INSERT INTO public.subsidy_items (
  id, category, term, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, approved_amount, actual_amount, receipt_url, justification,
  status, ledger_mode, filing_locked, deleted_at
)
SELECT ('d8500000-0000-4000-8000-0000000000' || lpad(v.n::text, 2, '0'))::uuid,
  'activity', 1, 'equipment', 'd8300000-0000-4000-8000-000000000001',
  'd8000000-0000-4000-8000-000000000001', v.fy, 'PR8 item ' || v.n, 12000,
  v.approved, v.actual, v.receipt, 'pr8', v.status::public.subsidy_status, v.mode, v.locked,
  CASE WHEN v.deleted THEN now() END
FROM (VALUES
  (1, 'pending', NULL, 0, NULL, 2097, 'legacy_virtual', false, false),
  (2, 'accounting_received', NULL, 0, NULL, 2097, 'legacy_virtual', false, false),
  (3, 'approved', 10000, 0, NULL, 2097, 'legacy_virtual', false, false),
  (4, 'approved', 10000, 12000, NULL, 2097, 'legacy_virtual', false, false),
  (5, 'approved', 10000, 0, 'd8000000-0000-4000-8000-000000000001/item05.jpg', 2097, 'legacy_virtual', false, false),
  (6, 'approved', NULL, 0, NULL, 2097, 'legacy_virtual', false, false),
  (7, 'receipt_received', 10000, 9000, NULL, 2097, 'legacy_virtual', false, false),
  (8, 'unexecuted', 10000, 5000, NULL, 2097, 'legacy_virtual', false, false),
  (9, 'unexecuted', 10000, 0, NULL, 2097, 'legacy_virtual', false, false),
  (10, 'receipt_submitted', 10000, 9000, NULL, 2097, 'legacy_virtual', false, false),
  (11, 'paid', 10000, 9000, NULL, 2097, 'legacy_virtual', false, false),
  (12, 'rejected', NULL, 0, NULL, 2097, 'legacy_virtual', false, false),
  (13, 'application_rejected', NULL, 0, NULL, 2097, 'legacy_virtual', false, false),
  (14, 'approved', 10000, 4000, NULL, 2096, 'legacy_virtual', false, false),
  (15, 'approved', 10000, 0, NULL, 2097, 'legacy_virtual', false, true),
  (16, 'approved', 10000, 0, NULL, 2097, 'linked', false, false),
  (17, 'approved', 10000, 0, NULL, 2097, 'legacy_virtual', true, false),
  (18, 'approved', 10000, 0, NULL, 2097, 'legacy_virtual', false, false),
  (19, 'approved', 10000, 3000, NULL, 2097, 'legacy_virtual', false, false),
  (20, 'approved', 10000, 3000, NULL, 2097, 'legacy_virtual', false, false),
  (21, 'approved', 10000, 3000, NULL, 2097, 'legacy_virtual', false, false),
  (22, 'paid', 10000, 2000, NULL, 2097, 'legacy_virtual', false, false),
  (23, 'approved', 10000, 0, NULL, 2097, 'legacy_virtual', false, false),
  (30, 'approved', 8000, 0, NULL, 2097, 'legacy_virtual', false, false),
  (31, 'pending', NULL, 0, NULL, 2097, 'legacy_virtual', false, false),
  (32, 'approved', 10000, 0, NULL, 2097, 'legacy_virtual', false, false),
  (51, 'approved', 10000, 0, NULL, 2097, 'linked', false, false),
  (52, 'approved', 10000, 0, NULL, 2097, 'linked', false, false),
  (53, 'paid', 10000, 0, NULL, 2097, 'linked', false, false),
  (54, 'receipt_received', 10000, 0, NULL, 2097, 'linked', false, false)
) AS v(n, status, approved, actual, receipt, fy, mode, locked, deleted);
INSERT INTO public.subsidy_item_filings (subsidy_item_id, filing_no, item_version, from_status,
  filed_by, snapshot, snapshot_sha256, operation_id)
VALUES ('d8500000-0000-4000-8000-000000000018', 1, 1, 'receipt_received',
  'd8000000-0000-4000-8000-000000000002', '{"schema_version":1}'::jsonb, repeat('a', 64), gen_random_uuid());

-- Transactions: group G, FY 2097, pending expenses with a receipt, created by
-- the applicant unless noted.
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id, financial_account_id,
  transaction_kind, approval_status, created_by, approved_by, approved_at, receipt_url,
  subsidy_item_id, transfer_id, deleted_at
)
SELECT ('d8600000-0000-4000-8000-0000000000' || lpad(v.n::text, 2, '0'))::uuid,
  DATE '2097-06-01', v.amount, 'PR8 tx ' || v.n, v.grp::uuid, v.fy,
  'd8700000-0000-4000-8000-000000000001', v.kind, v.approval::public.approval_status,
  COALESCE(v.creator, 'd8000000-0000-4000-8000-000000000001')::uuid,
  CASE WHEN v.approval IN ('approved', 'refunded') THEN 'd8000000-0000-4000-8000-000000000002'::uuid END,
  CASE WHEN v.approval IN ('approved', 'refunded') THEN now() END,
  CASE WHEN v.receipt THEN 'd8000000-0000-4000-8000-000000000001/t' || v.n || '.jpg' END,
  v.fk::uuid, CASE WHEN v.kind = 'transfer' THEN gen_random_uuid() END,
  CASE WHEN v.deleted THEN now() END
FROM (VALUES
  (1, -12000, 'expense', 'pending', true, 'd8300000-0000-4000-8000-000000000001', 2097, NULL, NULL, false),
  (2, -3000, 'expense', 'pending', true, 'd8300000-0000-4000-8000-000000000001', 2097, NULL, NULL, false),
  (3, -5000, 'expense', 'pending', true, 'd8300000-0000-4000-8000-000000000001', 2097, NULL, NULL, false),
  (10, 1000, 'income', 'pending', true, 'd8300000-0000-4000-8000-000000000001', 2097, NULL, NULL, false),
  (11, -1000, 'transfer', 'pending', true, 'd8300000-0000-4000-8000-000000000001', 2097, NULL, NULL, false),
  (12, -1000, 'expense', 'rejected', true, 'd8300000-0000-4000-8000-000000000001', 2097, NULL, NULL, false),
  (13, -1000, 'expense', 'pending', true, 'd8300000-0000-4000-8000-000000000001', 2097, NULL, NULL, true),
  (14, -1000, 'expense', 'pending', false, 'd8300000-0000-4000-8000-000000000001', 2097, NULL, NULL, false),
  (15, -1000, 'expense', 'pending', true, 'd8300000-0000-4000-8000-000000000002', 2097, NULL, NULL, false),
  (16, -4000, 'expense', 'refunded', true, 'd8300000-0000-4000-8000-000000000001', 2097, NULL, NULL, false),
  (17, -6000, 'expense', 'refunded', true, 'd8300000-0000-4000-8000-000000000001', 2097, NULL, NULL, false),
  (18, -10000, 'expense', 'approved', true, 'd8300000-0000-4000-8000-000000000001', 2097, NULL, NULL, false),
  (19, -6000, 'expense', 'pending', true, 'd8300000-0000-4000-8000-000000000001', 2097, NULL, NULL, false),
  (20, -6000, 'expense', 'pending', true, 'd8300000-0000-4000-8000-000000000001', 2097, NULL, NULL, false),
  (22, -1000, 'expense', 'pending', true, 'd8300000-0000-4000-8000-000000000001', 2096, NULL, NULL, false),
  (23, -2000, 'expense', 'pending', true, 'd8300000-0000-4000-8000-000000000001', 2097, NULL, 'd8500000-0000-4000-8000-000000000022', false),
  (24, -1000, 'expense', 'pending', true, 'd8300000-0000-4000-8000-000000000001', 2097, NULL, NULL, false),
  (40, -3000, 'expense', 'pending', true, 'd8300000-0000-4000-8000-000000000001', 2097, NULL, 'd8500000-0000-4000-8000-000000000019', false),
  (41, -3000, 'expense', 'pending', true, 'd8300000-0000-4000-8000-000000000001', 2097, NULL, 'd8500000-0000-4000-8000-000000000020', true),
  (42, -3000, 'expense', 'rejected', true, 'd8300000-0000-4000-8000-000000000001', 2097, NULL, 'd8500000-0000-4000-8000-000000000021', false),
  (43, -1000, 'expense', 'pending', true, 'd8300000-0000-4000-8000-000000000001', 2097, NULL, NULL, false),
  (50, -1000, 'expense', 'pending', true, 'd8300000-0000-4000-8000-000000000001', 2097, 'd8000000-0000-4000-8000-000000000002', NULL, false)
) AS v(n, amount, kind, approval, receipt, grp, fy, creator, fk, deleted);
-- Existing links (deferred PR4 invariants are never checked: the file rolls
-- back). T16 refunded + linked, T18 partly allocated, T19 frozen sibling,
-- T20 sibling in 領収書受領済, T24 carries a grant link, T43 makes item 23 an
-- inconsistent legacy item.
INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by) VALUES
  ('d8500000-0000-4000-8000-000000000051', 'd8600000-0000-4000-8000-000000000016', 'purchase', 4000, 'd8000000-0000-4000-8000-000000000002'),
  ('d8500000-0000-4000-8000-000000000052', 'd8600000-0000-4000-8000-000000000018', 'purchase', 8000, 'd8000000-0000-4000-8000-000000000002'),
  ('d8500000-0000-4000-8000-000000000053', 'd8600000-0000-4000-8000-000000000019', 'purchase', 5000, 'd8000000-0000-4000-8000-000000000002'),
  ('d8500000-0000-4000-8000-000000000054', 'd8600000-0000-4000-8000-000000000020', 'purchase', 5000, 'd8000000-0000-4000-8000-000000000002'),
  ('d8500000-0000-4000-8000-000000000051', 'd8600000-0000-4000-8000-000000000024', 'grant', 1000, 'd8000000-0000-4000-8000-000000000002'),
  ('d8500000-0000-4000-8000-000000000023', 'd8600000-0000-4000-8000-000000000043', 'purchase', 1000, 'd8000000-0000-4000-8000-000000000002');

-- ---------------------------------------------------------------------------
-- 1-4. Catalog
-- ---------------------------------------------------------------------------
SELECT is((SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'convert_subsidy_to_linked'), 1::bigint,
  'convert_subsidy_to_linked has exactly one overload');
SELECT is((SELECT p.oid::regprocedure::text FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'convert_subsidy_to_linked'),
  'convert_subsidy_to_linked(uuid,subsidy_status,integer,jsonb,jsonb,text,boolean)',
  'convert_subsidy_to_linked has the specified signature');
SELECT is((SELECT row(pg_get_userbyid(p.proowner), p.prosecdef, p.proconfig)::text FROM pg_proc p
  WHERE p.oid = 'public.convert_subsidy_to_linked(uuid,public.subsidy_status,integer,jsonb,jsonb,text,boolean)'::regprocedure),
  row('postgres', true, ARRAY['search_path=""'])::text, 'convert RPC: owner postgres, definer, empty search_path');
SELECT is((SELECT row(pg_get_userbyid(p.proowner), p.prosecdef, p.provolatile, p.proconfig)::text FROM pg_proc p
  WHERE p.oid = 'public.get_subsidy_conversion_inventory()'::regprocedure),
  row('postgres', false, 's'::"char", ARRAY['search_path=""'])::text, 'inventory RPC: owner postgres, invoker, stable, empty search_path');
SELECT is((SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'get_subsidy_conversion_inventory'), 1::bigint,
  'the inventory RPC has exactly one overload');
SELECT ok(has_function_privilege('authenticated', 'public.convert_subsidy_to_linked(uuid,public.subsidy_status,integer,jsonb,jsonb,text,boolean)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.convert_subsidy_to_linked(uuid,public.subsidy_status,integer,jsonb,jsonb,text,boolean)', 'EXECUTE')
  AND NOT has_function_privilege('service_role', 'public.convert_subsidy_to_linked(uuid,public.subsidy_status,integer,jsonb,jsonb,text,boolean)', 'EXECUTE'),
  'convert RPC: EXECUTE for authenticated only');
SELECT ok(has_function_privilege('authenticated', 'public.get_subsidy_conversion_inventory()', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.get_subsidy_conversion_inventory()', 'EXECUTE')
  AND NOT has_function_privilege('service_role', 'public.get_subsidy_conversion_inventory()', 'EXECUTE'),
  'inventory RPC: EXECUTE for authenticated only');
SELECT is((SELECT count(*) FROM pg_proc p
  WHERE p.oid IN ('public.convert_subsidy_to_linked(uuid,public.subsidy_status,integer,jsonb,jsonb,text,boolean)'::regprocedure,
                  'public.get_subsidy_conversion_inventory()'::regprocedure)
    AND EXISTS (SELECT 1 FROM aclexplode(p.proacl) a WHERE a.grantee = 0)), 0::bigint,
  'neither public RPC grants EXECUTE to PUBLIC');

-- Private helpers: owner postgres, empty search_path; only the two
-- IMMUTABLE table-free helpers are executable by authenticated.
SELECT is((SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'private'
    AND (p.proname LIKE 'subsidy\_conversion\_%' OR p.proname IN ('subsidy_legacy_virtual_contribution',
      'guard_subsidy_item_conversions_immutable'))
    AND pg_get_userbyid(p.proowner) = 'postgres' AND p.proconfig = ARRAY['search_path=""']
    AND NOT p.prosecdef), 8::bigint, 'eight private PR8 helpers, all postgres-owned invoker with empty search_path');
SELECT is((SELECT string_agg(p.proname, ',' ORDER BY p.proname) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'private'
    AND (p.proname LIKE 'subsidy\_conversion\_%' OR p.proname IN ('subsidy_legacy_virtual_contribution',
      'guard_subsidy_item_conversions_immutable'))
    AND has_function_privilege('authenticated', p.oid, 'EXECUTE')),
  'subsidy_conversion_classify,subsidy_legacy_virtual_contribution',
  'only the classifier and the contribution helper are executable by authenticated');
SELECT is((SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'private'
    AND (p.proname LIKE 'subsidy\_conversion\_%' OR p.proname IN ('subsidy_legacy_virtual_contribution',
      'guard_subsidy_item_conversions_immutable'))
    AND (has_function_privilege('anon', p.oid, 'EXECUTE') OR has_function_privilege('service_role', p.oid, 'EXECUTE')
      OR EXISTS (SELECT 1 FROM aclexplode(p.proacl) a WHERE a.grantee = 0))), 0::bigint,
  'no private PR8 helper is executable by anon, service_role or PUBLIC');
SELECT is((SELECT string_agg(p.proname || ':' || p.provolatile::text, ',' ORDER BY p.proname) FROM pg_proc p
  JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'private' AND p.proname IN ('subsidy_conversion_classify', 'subsidy_legacy_virtual_contribution')),
  'subsidy_conversion_classify:i,subsidy_legacy_virtual_contribution:i', 'the two shared helpers are IMMUTABLE');

-- 2. Conversion table.
SELECT columns_are('public', 'subsidy_item_conversions', ARRAY['id', 'subsidy_item_id', 'schema_version',
  'converted_by', 'converted_at', 'reason', 'classification', 'item_before', 'item_version_after',
  'legacy_virtual', 'attached_transactions', 'report_delta', 'operation_id'], 'conversion table columns');
SELECT is((SELECT count(*) FROM pg_constraint c WHERE c.conrelid = 'public.subsidy_item_conversions'::regclass
  AND c.contype = 'f' AND c.conkey @> ARRAY[(SELECT attnum FROM pg_attribute
    WHERE attrelid = 'public.subsidy_item_conversions'::regclass AND attname = 'subsidy_item_id')]),
  0::bigint, 'subsidy_item_id has no foreign key (review S1)');
SELECT is((SELECT count(*) FROM pg_constraint c WHERE c.conrelid = 'public.subsidy_item_conversions'::regclass
  AND c.contype = 'u'), 2::bigint, 'subsidy_item_id and operation_id are unique');
SELECT ok((SELECT relrowsecurity FROM pg_class WHERE oid = 'public.subsidy_item_conversions'::regclass),
  'RLS is enabled on subsidy_item_conversions');
SELECT is((SELECT string_agg(r.rolname || '=' || a.privilege_type, ',' ORDER BY r.rolname, a.privilege_type)
  FROM pg_class c, aclexplode(c.relacl) a JOIN pg_roles r ON r.oid = a.grantee
  WHERE c.oid = 'public.subsidy_item_conversions'::regclass AND a.grantee <> c.relowner),
  'authenticated=SELECT', 'conversion table ACL: SELECT for authenticated, nothing else');
SELECT is((SELECT count(*) FROM pg_class c, aclexplode(c.relacl) a
  WHERE c.oid = 'public.subsidy_item_conversions'::regclass AND a.grantee = 0), 0::bigint,
  'no PUBLIC grant on the conversion table');
SELECT is((SELECT string_agg(policyname || ':' || permissive || ':' || cmd, ',' ORDER BY policyname)
  FROM pg_policies WHERE schemaname = 'public' AND tablename = 'subsidy_item_conversions'),
  'subsidy_item_conversions_select:PERMISSIVE:SELECT,temp_password_gate_subsidy_item_conversions:RESTRICTIVE:ALL,visibility_subsidy_item_conversions_select:RESTRICTIVE:SELECT',
  'conversion policies mirror the filing records');
SELECT is((SELECT string_agg(t.tgname || ':' || t.tgenabled::text, ',' ORDER BY t.tgname) FROM pg_trigger t
  WHERE t.tgrelid = 'public.subsidy_item_conversions'::regclass AND NOT t.tgisinternal),
  'subsidy_item_conversions_immutable:O,subsidy_item_conversions_no_truncate:O',
  'immutability and TRUNCATE triggers are installed and enabled');

-- CHECK violations, each rejected (inserted as the owner).
CREATE TEMP TABLE pr8_check_case(label text, sql text);
INSERT INTO pr8_check_case VALUES
  ('schema_version', $$INSERT INTO public.subsidy_item_conversions(subsidy_item_id, schema_version, converted_by, reason, classification, item_before, item_version_after, legacy_virtual, report_delta, operation_id) VALUES (gen_random_uuid(), 2, 'd8000000-0000-4000-8000-000000000002', 'r', 'no_money', '{}', 2, '{}', '{}', gen_random_uuid())$$),
  ('blank reason', $$INSERT INTO public.subsidy_item_conversions(subsidy_item_id, converted_by, reason, classification, item_before, item_version_after, legacy_virtual, report_delta, operation_id) VALUES (gen_random_uuid(), 'd8000000-0000-4000-8000-000000000002', '  ', 'no_money', '{}', 2, '{}', '{}', gen_random_uuid())$$),
  ('long reason', $$INSERT INTO public.subsidy_item_conversions(subsidy_item_id, converted_by, reason, classification, item_before, item_version_after, legacy_virtual, report_delta, operation_id) VALUES (gen_random_uuid(), 'd8000000-0000-4000-8000-000000000002', repeat('x', 1001), 'no_money', '{}', 2, '{}', '{}', gen_random_uuid())$$),
  ('classification', $$INSERT INTO public.subsidy_item_conversions(subsidy_item_id, converted_by, reason, classification, item_before, item_version_after, legacy_virtual, report_delta, operation_id) VALUES (gen_random_uuid(), 'd8000000-0000-4000-8000-000000000002', 'r', 'purchase_not_filed', '{}', 2, '{}', '{}', gen_random_uuid())$$),
  ('item_before', $$INSERT INTO public.subsidy_item_conversions(subsidy_item_id, converted_by, reason, classification, item_before, item_version_after, legacy_virtual, report_delta, operation_id) VALUES (gen_random_uuid(), 'd8000000-0000-4000-8000-000000000002', 'r', 'no_money', '[]', 2, '{}', '{}', gen_random_uuid())$$),
  ('item_version_after', $$INSERT INTO public.subsidy_item_conversions(subsidy_item_id, converted_by, reason, classification, item_before, item_version_after, legacy_virtual, report_delta, operation_id) VALUES (gen_random_uuid(), 'd8000000-0000-4000-8000-000000000002', 'r', 'no_money', '{}', 0, '{}', '{}', gen_random_uuid())$$),
  ('legacy_virtual', $$INSERT INTO public.subsidy_item_conversions(subsidy_item_id, converted_by, reason, classification, item_before, item_version_after, legacy_virtual, report_delta, operation_id) VALUES (gen_random_uuid(), 'd8000000-0000-4000-8000-000000000002', 'r', 'no_money', '{}', 2, '1', '{}', gen_random_uuid())$$),
  ('attached_transactions', $$INSERT INTO public.subsidy_item_conversions(subsidy_item_id, converted_by, reason, classification, item_before, item_version_after, legacy_virtual, attached_transactions, report_delta, operation_id) VALUES (gen_random_uuid(), 'd8000000-0000-4000-8000-000000000002', 'r', 'no_money', '{}', 2, '{}', '{}', '{}', gen_random_uuid())$$),
  ('report_delta', $$INSERT INTO public.subsidy_item_conversions(subsidy_item_id, converted_by, reason, classification, item_before, item_version_after, legacy_virtual, report_delta, operation_id) VALUES (gen_random_uuid(), 'd8000000-0000-4000-8000-000000000002', 'r', 'no_money', '{}', 2, '{}', '"x"', gen_random_uuid())$$);
SELECT throws_ok(c.sql, '23514', NULL, 'CHECK rejects an invalid ' || c.label) FROM pr8_check_case AS c ORDER BY c.label;

-- Immutability for the owner, service_role and authenticated.
INSERT INTO public.subsidy_item_conversions (id, subsidy_item_id, converted_by, reason, classification,
  item_before, item_version_after, legacy_virtual, report_delta, operation_id)
VALUES ('d8900000-0000-4000-8000-000000000099', 'd8900000-0000-4000-8000-000000000098',
  'd8000000-0000-4000-8000-000000000002', 'fixture', 'no_money', '{}', 2, '{}', '{}',
  'd8900000-0000-4000-8000-000000000097');
SELECT throws_ok($$UPDATE public.subsidy_item_conversions SET reason = 'x' WHERE id = 'd8900000-0000-4000-8000-000000000099'$$,
  '42501', 'subsidy_conversion_immutable', 'the owner cannot update a conversion record');
SELECT throws_ok($$DELETE FROM public.subsidy_item_conversions WHERE id = 'd8900000-0000-4000-8000-000000000099'$$,
  '42501', 'subsidy_conversion_immutable', 'the owner cannot delete a conversion record');
SELECT throws_ok($$TRUNCATE public.subsidy_item_conversions$$,
  '42501', 'subsidy_conversion_immutable', 'the owner cannot truncate the conversion records');
SET LOCAL ROLE service_role;
SELECT throws_ok($$TRUNCATE public.subsidy_item_conversions$$, '42501', NULL, 'service_role cannot truncate');
SELECT throws_ok($$DELETE FROM public.subsidy_item_conversions$$, '42501', NULL, 'service_role cannot delete');
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000003');
SELECT throws_ok($$INSERT INTO public.subsidy_item_conversions(subsidy_item_id, converted_by, reason, classification, item_before, item_version_after, legacy_virtual, report_delta, operation_id) VALUES (gen_random_uuid(), 'd8000000-0000-4000-8000-000000000003', 'r', 'no_money', '{}', 2, '{}', '{}', gen_random_uuid())$$,
  '42501', NULL, 'admin cannot insert a conversion record directly');
SELECT throws_ok($$UPDATE public.subsidy_item_conversions SET reason = 'x'$$, '42501', NULL, 'admin cannot update a conversion record');
SELECT throws_ok($$TRUNCATE public.subsidy_item_conversions$$, '42501', NULL, 'authenticated cannot truncate');
SELECT is((SELECT count(*) FROM public.subsidy_item_conversions WHERE id = 'd8900000-0000-4000-8000-000000000099'),
  1::bigint, 'admin reads conversion records');
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000002');
SELECT is((SELECT count(*) FROM public.subsidy_item_conversions WHERE id = 'd8900000-0000-4000-8000-000000000099'),
  1::bigint, '会計 reads conversion records');
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000001');
SELECT is((SELECT count(*) FROM public.subsidy_item_conversions), 0::bigint, 'a member reads no conversion record');
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000004');
SELECT is((SELECT count(*) FROM public.subsidy_item_conversions), 0::bigint, 'Tier 7 with 会計 reads no conversion record');
RESET ROLE;

-- 4. Existing functions are untouched (CR-normalized hashes).
SELECT is(md5(replace(p.prosrc, E'\r', '')), v.hash, v.label)
FROM (VALUES
  ('public.set_subsidy_status(uuid,public.subsidy_status,integer,public.subsidy_status,text,integer,boolean,boolean)', 'f60f287dc1f2d7b68af7cb190286df8c', 'set_subsidy_status body is unchanged'),
  ('public.get_budget_usage(integer)', 'a71e75d0d2c5125748b17913e75073e8', 'get_budget_usage body is unchanged'),
  ('public.record_subsidy_purchase(uuid,jsonb,jsonb,jsonb)', 'cfaa357e69fa8fcaf9ace9d2afc5a448', 'record_subsidy_purchase body is unchanged'),
  -- #215 (20261216100000) deliberately adds the applicant branch; the pin moved
  -- from ffad93623decc07963ad174cb07591a4 and PR8 itself still leaves it alone.
  ('public.link_existing_subsidy_purchase(uuid,integer,jsonb,jsonb)', 'c9dadd3ff303a4b8dccd29104decb8da', 'link_existing_subsidy_purchase body is the #215 version'),
  ('public.update_linked_purchase(uuid,integer,jsonb,jsonb,jsonb,text)', '9b1bd118cd9aa42bcff7b4645a7eb3d7', 'update_linked_purchase body is unchanged'),
  ('public.delete_linked_purchase(uuid,integer,jsonb,text)', 'ff6143335750fd3002d176d1fda5d421', 'delete_linked_purchase body is unchanged'),
  ('public.decide_linked_purchase(uuid,integer,text,uuid,jsonb,jsonb,text)', 'e3511b976a876e3683ebec81b7fe6afb', 'decide_linked_purchase body is unchanged'),
  ('public.correct_linked_purchase_allocation(uuid,integer,jsonb,jsonb,text,boolean)', '37f3ae7f17d8c945094981ad974b4716', 'correct_linked_purchase_allocation body is unchanged'),
  ('public.soft_delete_subsidy_item(uuid)', 'c4e44605ffffce7b3f70e1037826469d', 'soft_delete_subsidy_item body is unchanged'),
  ('private.subsidy_grant_execute(text,uuid,integer,jsonb,jsonb,jsonb,jsonb,text,boolean,boolean)', '0e608ab439518eaf1f9ff2359696bae1', 'the PR7 grant engine body is unchanged'),
  ('private.transaction_has_any_grant_link(uuid)', '171f0595dcca6a83f7edadbd0bf0b6eb', '7c N2 helper body is unchanged (comment only)')
) AS v(sig, hash, label)
JOIN pg_proc AS p ON p.oid = v.sig::regprocedure;
SELECT ok(obj_description('private.transaction_has_any_grant_link(uuid)'::regprocedure, 'pg_proc')
  LIKE 'Same body as private.subsidy_grant_has_link%', '7c N2: the duplicate helper carries its explanatory comment');
SELECT ok(has_function_privilege('authenticated', 'private.transaction_has_any_grant_link(uuid)', 'EXECUTE')
  AND NOT has_function_privilege('authenticated', 'private.subsidy_grant_has_link(uuid)', 'EXECUTE'),
  '7c N2: the helper ACLs are unchanged');

-- ---------------------------------------------------------------------------
-- 5. Authorization matrix (flag false; dry-runs on a convertible item)
-- ---------------------------------------------------------------------------
SET LOCAL ROLE anon;
SELECT throws_ok($$SELECT public.convert_subsidy_to_linked('d8500000-0000-4000-8000-000000000003', 'approved', 1, '[]', NULL, 'r', true)$$,
  '42501', 'permission denied for function convert_subsidy_to_linked', 'anon has no EXECUTE');
SELECT throws_ok($$SELECT public.get_subsidy_conversion_inventory()$$,
  '42501', 'permission denied for function get_subsidy_conversion_inventory', 'anon cannot read the inventory');
RESET ROLE;
SET LOCAL ROLE service_role;
SELECT throws_ok($$SELECT public.convert_subsidy_to_linked('d8500000-0000-4000-8000-000000000003', 'approved', 1, '[]', NULL, 'r', true)$$,
  '42501', 'permission denied for function convert_subsidy_to_linked', 'service_role has no EXECUTE');
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated"}', true);
SELECT throws_ok($$SELECT pg_temp.conv('d8500000-0000-4000-8000-000000000003')$$,
  '42501', 'subsidy_auth_required', 'an authenticated claim without a subject is refused');
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000006', '{"app_metadata":{"must_change_password":true}}');
SELECT throws_ok($$SELECT pg_temp.conv('d8500000-0000-4000-8000-000000000003')$$,
  '42501', 'subsidy_password_change_required', 'a password-change-pending 会計 is refused');
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000007');
SELECT throws_ok($$SELECT pg_temp.conv('d8500000-0000-4000-8000-000000000003')$$,
  '42501', 'subsidy_purchase_permission_denied', 'an inactive (deleted) 会計 profile is refused by the shared actor check');
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000004');
SELECT throws_ok($$SELECT pg_temp.conv('d8500000-0000-4000-8000-000000000003')$$,
  '42501', 'subsidy_purchase_permission_denied', 'Tier 7 with 会計 is refused');
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000005');
SELECT throws_ok($$SELECT pg_temp.conv('d8500000-0000-4000-8000-000000000003')$$,
  '42501', 'subsidy_purchase_permission_denied', 'Tier 7 without a privileged role is refused');
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000001');
SELECT throws_ok($$SELECT pg_temp.conv('d8500000-0000-4000-8000-000000000003')$$,
  '42501', 'subsidy_conversion_permission_denied', 'an active applicant is refused');
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000002');
SELECT is((pg_temp.conv('d8500000-0000-4000-8000-000000000003') ->> 'dry_run'), 'true', '会計 may preview');
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000003');
SELECT is((pg_temp.conv('d8500000-0000-4000-8000-000000000003') ->> 'dry_run'), 'true', 'admin may preview');

-- ---------------------------------------------------------------------------
-- 6. Flag false: the preview works, execution is refused, nothing is written
-- ---------------------------------------------------------------------------
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000002');
CREATE TEMP TABLE pr8_state(label text PRIMARY KEY, value text);
GRANT ALL ON pr8_state TO authenticated;
INSERT INTO pr8_state VALUES ('flag_off_before', pg_temp.state());
SELECT is(pg_temp.codes(pg_temp.conv('d8500000-0000-4000-8000-000000000003')), 'subsidy_linked_feature_disabled',
  'flag false: dry-run reports the flag as its only blocker');
SELECT is((pg_temp.conv('d8500000-0000-4000-8000-000000000003') ->> 'can_execute'), 'false',
  'flag false: the preview is not executable');
SELECT is((pg_temp.conv('d8500000-0000-4000-8000-000000000003') -> 'report_delta'),
  pg_temp.edelta('d8500000-0000-4000-8000-000000000003') || '{"remaining":-10000}'::jsonb,
  'flag false: the preview reports the exact report delta');
SELECT throws_ok($$SELECT pg_temp.conv('d8500000-0000-4000-8000-000000000003', '[]', false)$$,
  '42501', 'subsidy_linked_feature_disabled', 'flag false: execution is refused');
SELECT is(pg_temp.state(), (SELECT value FROM pr8_state WHERE label = 'flag_off_before'),
  'flag false: previews and the refused execution wrote nothing');
RESET ROLE;

UPDATE public.system_config SET value = 'true' WHERE key = 'subsidy_linked_ledger_enabled';

-- ---------------------------------------------------------------------------
-- 7. Item states (§7.5): dry-run classification and execution error
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE pr8_item_case(n integer, txs jsonb, class text, reason text, codes text, sqlstate text, message text);
INSERT INTO pr8_item_case VALUES
  (2, '[{"t":1,"a":100}]', 'convertible', 'no_money', 'subsidy_conversion_purchase_not_allowed', '22023', 'subsidy_conversion_purchase_not_allowed'),
  (4, '[]', 'needs_manual_action', 'purchase_not_filed', 'subsidy_conversion_purchase_required', '42501', 'subsidy_conversion_purchase_required'),
  (5, '[]', 'needs_manual_action', 'receipt_without_actual', 'subsidy_conversion_purchase_required', '42501', 'subsidy_conversion_purchase_required'),
  (6, '[]', 'needs_manual_action', 'approved_amount_missing', 'subsidy_conversion_approved_amount_required', '42501', 'subsidy_conversion_approved_amount_required'),
  (7, '[]', 'needs_manual_action', 'move_back_to_approved', 'subsidy_conversion_move_back_required', '42501', 'subsidy_conversion_move_back_required'),
  (8, '[]', 'needs_manual_action', 'reimbursement_not_filed', 'subsidy_conversion_purchase_required', '42501', 'subsidy_conversion_purchase_required'),
  (9, '[]', 'not_convertible', 'unexecuted_no_purchase', 'subsidy_conversion_purchase_required', '42501', 'subsidy_conversion_purchase_required'),
  (10, '[]', 'not_convertible', 'submitted_stays_legacy', 'subsidy_conversion_status_not_convertible', '42501', 'subsidy_conversion_status_not_convertible'),
  (11, '[]', 'not_convertible', 'paid_stays_legacy', 'subsidy_conversion_status_not_convertible', '42501', 'subsidy_conversion_status_not_convertible'),
  (12, '[]', 'not_convertible', 'terminal_no_money', 'subsidy_conversion_status_not_convertible', '42501', 'subsidy_conversion_status_not_convertible'),
  (13, '[]', 'not_convertible', 'terminal_no_money', 'subsidy_conversion_status_not_convertible', '42501', 'subsidy_conversion_status_not_convertible'),
  (14, '[]', 'needs_manual_action', 'purchase_not_filed', 'subsidy_conversion_not_current_year,subsidy_conversion_purchase_required', '42501', 'subsidy_conversion_not_current_year'),
  (16, '[]', 'not_convertible', 'already_linked', 'subsidy_conversion_already_linked', '42501', 'subsidy_conversion_already_linked'),
  (17, '[]', 'needs_manual_action', 'inconsistent_legacy_state', 'subsidy_conversion_inconsistent_state', '42501', 'subsidy_conversion_inconsistent_state'),
  (18, '[]', 'needs_manual_action', 'inconsistent_legacy_state', 'subsidy_conversion_inconsistent_state', '42501', 'subsidy_conversion_inconsistent_state'),
  (19, '[]', 'needs_manual_action', 'legacy_fk_transactions', 'subsidy_conversion_legacy_fk_present', '42501', 'subsidy_conversion_legacy_fk_present'),
  (20, '[]', 'needs_manual_action', 'legacy_fk_transactions', 'subsidy_conversion_legacy_fk_present', '42501', 'subsidy_conversion_legacy_fk_present'),
  (21, '[]', 'needs_manual_action', 'legacy_fk_transactions', 'subsidy_conversion_legacy_fk_present', '42501', 'subsidy_conversion_legacy_fk_present'),
  (22, '[]', 'not_convertible', 'paid_stays_legacy', 'subsidy_conversion_status_not_convertible', '42501', 'subsidy_conversion_status_not_convertible'),
  (23, '[]', 'needs_manual_action', 'inconsistent_legacy_state', 'subsidy_conversion_inconsistent_state', '42501', 'subsidy_conversion_inconsistent_state');
CREATE FUNCTION pg_temp.case_txs(p_txs jsonb)
RETURNS jsonb LANGUAGE sql AS $$
  SELECT COALESCE(jsonb_agg(pg_temp.tx(('d8600000-0000-4000-8000-0000000000' || lpad(e.value ->> 't', 2, '0'))::uuid,
    (e.value ->> 'a')::integer)), '[]'::jsonb)
  FROM jsonb_array_elements(p_txs) AS e(value);
$$;
CREATE FUNCTION pg_temp.item(p_n integer)
RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('d8500000-0000-4000-8000-0000000000' || lpad(p_n::text, 2, '0'))::uuid;
$$;
CREATE FUNCTION pg_temp.t(p_n integer)
RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT ('d8600000-0000-4000-8000-0000000000' || lpad(p_n::text, 2, '0'))::uuid;
$$;
GRANT EXECUTE ON FUNCTION pg_temp.case_txs(jsonb), pg_temp.item(integer), pg_temp.t(integer) TO authenticated;
GRANT SELECT ON pr8_item_case TO authenticated;

SET LOCAL ROLE authenticated;
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000002');
INSERT INTO pr8_state VALUES ('blocked_before', pg_temp.state());
SELECT is((pg_temp.conv(pg_temp.item(c.n), pg_temp.case_txs(c.txs)) -> 'classification'),
  jsonb_build_object('class', c.class, 'reason', c.reason), 'item ' || c.n || ' classification')
FROM pr8_item_case AS c ORDER BY c.n;
SELECT is(pg_temp.codes(pg_temp.conv(pg_temp.item(c.n), pg_temp.case_txs(c.txs))), c.codes,
  'item ' || c.n || ' dry-run blockers')
FROM pr8_item_case AS c ORDER BY c.n;
SELECT throws_ok(format('SELECT pg_temp.conv(pg_temp.item(%s), pg_temp.case_txs(%L), false)', c.n, c.txs),
  c.sqlstate, c.message, 'item ' || c.n || ' execution raises its first blocker')
FROM pr8_item_case AS c ORDER BY c.n;
SELECT throws_ok($$SELECT pg_temp.conv('d8500000-0000-4000-8000-000000000015')$$,
  'P0002', 'subsidy_item_not_found', 'a soft-deleted item is not found (dry-run)');
SELECT throws_ok($$SELECT pg_temp.conv('d8500000-0000-4000-8000-000000000015', '[]', false)$$,
  'P0002', 'subsidy_item_not_found', 'a soft-deleted item is not found (execution)');
SELECT throws_ok($$SELECT pg_temp.conv(gen_random_uuid())$$,
  'P0002', 'subsidy_item_not_found', 'an unknown item is not found');
SELECT is(pg_temp.codes(pg_temp.conv(pg_temp.item(22))), 'subsidy_conversion_status_not_convertible',
  'a paid item with one legacy FK transaction is refused as stays-legacy, not as an FK blocker');
SELECT is(pg_temp.codes(pg_temp.conv(pg_temp.item(2))), '', 'a pre-approval item without attachments is executable');
SELECT is(pg_temp.codes(pg_temp.conv(pg_temp.item(4), pg_temp.case_txs('[{"t":1,"a":12000}]'))), '',
  'approved with 実経費額 and an attachment is executable');
SELECT is((pg_temp.conv(pg_temp.item(4), pg_temp.case_txs('[{"t":1,"a":12000}]')) -> 'classification' ->> 'reason'),
  'approved_with_candidate', 'approved with 実経費額 and an attachment is approved_with_candidate');
SELECT is((pg_temp.conv(pg_temp.item(5), pg_temp.case_txs('[{"t":2,"a":3000}]')) -> 'classification' ->> 'reason'),
  'approved_no_purchase', 'an item receipt with an attachment converts as approved_no_purchase');
SELECT is((pg_temp.conv(pg_temp.item(8), pg_temp.case_txs('[{"t":3,"a":5000}]')) -> 'classification' ->> 'reason'),
  'unexecuted_with_candidate', 'a 未執行 item with an attachment is unexecuted_with_candidate');
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000003');
SELECT is(pg_temp.codes(pg_temp.conv(pg_temp.item(14))),
  'subsidy_conversion_not_current_year,subsidy_conversion_purchase_required', 'past FY is refused for admin too');
SELECT throws_ok($$SELECT pg_temp.conv(pg_temp.item(14), '[]', false)$$,
  '42501', 'subsidy_conversion_not_current_year', 'admin execution on a past FY item is refused');
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000002');
SELECT is(pg_temp.state(), (SELECT value FROM pr8_state WHERE label = 'blocked_before'),
  'blocked dry-runs and refused executions wrote nothing');

-- ---------------------------------------------------------------------------
-- 8. Transaction rules (dry-run on item 30 unless noted)
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE pr8_tx_case(t integer, a integer, codes text, label text);
INSERT INTO pr8_tx_case VALUES
  (10, 500, 'subsidy_purchase_state_invalid', 'an income transaction'),
  (11, 500, 'subsidy_purchase_state_invalid', 'a transfer'),
  (12, 500, 'subsidy_purchase_state_invalid', 'a rejected expense'),
  (23, 500, 'subsidy_purchase_state_invalid', 'an expense with a legacy FK'),
  (24, 500, 'subsidy_purchase_state_invalid', 'an expense with a grant link'),
  (14, 500, 'subsidy_receipt_required', 'an expense without a receipt'),
  (15, 500, 'subsidy_invalid_input', 'an expense of another group'),
  (16, 500, 'subsidy_transition_consult_required', 'a refunded expense that is already linked (PR5 Q1 = A)'),
  (17, 6000, '', 'the first attachment of a refunded expense'),
  (18, 3000, 'subsidy_purchase_allocation_exceeded', 'an allocation over the remaining capacity'),
  (18, 2000, '', 'an allocation that fills the remaining capacity'),
  (19, 1000, 'subsidy_purchase_locked', 'an expense whose sibling item is frozen'),
  (20, 1000, 'subsidy_transition_consult_required', 'an expense whose sibling item is in 領収書受領済'),
  (22, 500, 'subsidy_past_year_denied', 'a past-FY expense for 会計');
GRANT SELECT ON pr8_tx_case TO authenticated;
SELECT is(pg_temp.codes(pg_temp.conv(pg_temp.item(30), jsonb_build_array(pg_temp.tx(pg_temp.t(c.t), c.a)))),
  c.codes, 'transaction rule: ' || c.label)
FROM pr8_tx_case AS c ORDER BY c.t, c.a;
SELECT throws_ok(
  format('SELECT pg_temp.conv(pg_temp.item(30), jsonb_build_array(pg_temp.tx(pg_temp.t(%s), %s)), false)', c.t, c.a),
  CASE WHEN c.codes IN ('subsidy_purchase_state_invalid', 'subsidy_receipt_required', 'subsidy_invalid_input')
    THEN '22023' ELSE '42501' END,
  c.codes, 'execution rejects ' || c.label)
FROM pr8_tx_case AS c WHERE c.t IN (10, 11, 12, 14, 15, 20, 23, 24) ORDER BY c.t;
SELECT throws_ok($$SELECT pg_temp.conv(pg_temp.item(30), jsonb_build_array(pg_temp.tx(pg_temp.t(13), 500)))$$,
  'P0002', 'subsidy_purchase_not_found', 'a deleted expense is not found');
SELECT throws_ok($$SELECT pg_temp.conv(pg_temp.item(30), jsonb_build_array(pg_temp.tx(gen_random_uuid(), 500)))$$,
  'P0002', 'subsidy_purchase_not_found', 'an unknown expense is not found');
-- T21 (an expense without a fiscal year) was removed: Issue #66 made
-- transactions.fiscal_year_id NOT NULL, so that state can no longer exist
-- (transaction_fiscal_year_required.test.sql covers the constraint).
SELECT throws_ok($$SELECT pg_temp.conv(pg_temp.item(30), jsonb_build_array(pg_temp.tx(pg_temp.t(22), 500)), false)$$,
  '42501', 'subsidy_past_year_denied', 'execution: 会計 cannot attach a past-FY expense');
SELECT throws_ok($$SELECT pg_temp.conv(pg_temp.item(30), jsonb_build_array(pg_temp.tx(pg_temp.t(18), 3000)), false)$$,
  '22023', 'subsidy_purchase_allocation_exceeded', 'execution: allocation cap with existing siblings');
SELECT throws_ok($$SELECT pg_temp.conv(pg_temp.item(30), jsonb_build_array(pg_temp.tx(pg_temp.t(16), 500)), false)$$,
  '42501', 'subsidy_transition_consult_required', 'execution: refunded and already linked');
SELECT throws_ok($$SELECT pg_temp.conv(pg_temp.item(30), jsonb_build_array(pg_temp.tx(pg_temp.t(19), 1000)), false)$$,
  '42501', 'subsidy_purchase_locked', 'execution: frozen sibling');
SELECT is((pg_temp.conv(pg_temp.item(30), jsonb_build_array(pg_temp.tx(pg_temp.t(50), 1000))) -> 'warnings'),
  '["conversion_removes_virtual_income","conversion_self_involved","conversion_irreversible"]'::jsonb,
  'an expense created by the actor marks the preview self-involved');
SELECT is((pg_temp.conv(pg_temp.item(30), jsonb_build_array(pg_temp.tx(pg_temp.t(50), 1000))) ->> 'self_involved'),
  'true', 'self_involved is reported');
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000003');
SELECT is(pg_temp.codes(pg_temp.conv(pg_temp.item(30), jsonb_build_array(pg_temp.tx(pg_temp.t(22), 500)))), '',
  'admin may attach a past-FY expense');
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000002');

-- ---------------------------------------------------------------------------
-- 9. Input grammar (22023 before any lock)
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE pr8_grammar(label text, txs jsonb, delta jsonb, dry boolean);
INSERT INTO pr8_grammar VALUES
  ('null transaction list', NULL, NULL, true),
  ('object instead of a list', '{}', NULL, true),
  ('non-object entry', '[1]', NULL, true),
  ('unknown entry key', '[{"transaction_id":"d8600000-0000-4000-8000-000000000001","expected_version":1,"allocated_amount":1,"x":1}]', NULL, true),
  ('missing expected_version', '[{"transaction_id":"d8600000-0000-4000-8000-000000000001","allocated_amount":1}]', NULL, true),
  ('duplicate transaction', '[{"transaction_id":"d8600000-0000-4000-8000-000000000001","expected_version":1,"allocated_amount":1},{"transaction_id":"d8600000-0000-4000-8000-000000000001","expected_version":1,"allocated_amount":2}]', NULL, true),
  ('decimal allocation', '[{"transaction_id":"d8600000-0000-4000-8000-000000000001","expected_version":1,"allocated_amount":1.5}]', NULL, true),
  ('string allocation', '[{"transaction_id":"d8600000-0000-4000-8000-000000000001","expected_version":1,"allocated_amount":"1"}]', NULL, true),
  ('zero allocation', '[{"transaction_id":"d8600000-0000-4000-8000-000000000001","expected_version":1,"allocated_amount":0}]', NULL, true),
  ('overflowing allocation', '[{"transaction_id":"d8600000-0000-4000-8000-000000000001","expected_version":1,"allocated_amount":2147483648}]', NULL, true),
  ('null allocation', '[{"transaction_id":"d8600000-0000-4000-8000-000000000001","expected_version":1,"allocated_amount":null}]', NULL, true),
  ('bad transaction id', '[{"transaction_id":"x","expected_version":1,"allocated_amount":1}]', NULL, true),
  ('quantity with four decimals', '[{"transaction_id":"d8600000-0000-4000-8000-000000000001","expected_version":1,"allocated_amount":1,"actual_quantity":1.0001}]', NULL, true),
  ('negative unit price', '[{"transaction_id":"d8600000-0000-4000-8000-000000000001","expected_version":1,"allocated_amount":1,"actual_unit_price":-1}]', NULL, true),
  ('long purchase note', jsonb_build_array(jsonb_build_object('transaction_id','d8600000-0000-4000-8000-000000000001','expected_version',1,'allocated_amount',1,'purchase_note',repeat('x',501))), NULL, true),
  ('21 entries', (SELECT jsonb_agg(jsonb_build_object('transaction_id', gen_random_uuid(), 'expected_version', 1, 'allocated_amount', 1)) FROM generate_series(1, 21)), NULL, true),
  ('missing delta in execution', '[]', NULL, false),
  ('delta with an extra key', '[]', '{"fiscal_year_id":2097,"accounting_group_id":"d8300000-0000-4000-8000-000000000001","expenses":0,"pending":0,"income":-10000,"remaining":-10000}', false),
  ('delta with a missing key', '[]', '{"fiscal_year_id":2097,"accounting_group_id":"d8300000-0000-4000-8000-000000000001","expenses":0,"income":-10000}', false),
  ('delta with a decimal', '[]', '{"fiscal_year_id":2097,"accounting_group_id":"d8300000-0000-4000-8000-000000000001","expenses":0.5,"pending":0,"income":-10000}', false),
  ('delta with a string', '[]', '{"fiscal_year_id":2097,"accounting_group_id":"d8300000-0000-4000-8000-000000000001","expenses":"0","pending":0,"income":-10000}', true),
  ('delta not an object', '[]', '[]', true);
GRANT SELECT ON pr8_grammar TO authenticated;
SELECT throws_ok(format('SELECT public.convert_subsidy_to_linked(%L, %L, %s, %L::jsonb, %L::jsonb, %L, %L::boolean)',
    pg_temp.item(32), 'approved', 1, g.txs, g.delta, '理由', g.dry),
  '22023', 'subsidy_invalid_input', 'grammar: ' || g.label)
FROM pr8_grammar AS g ORDER BY g.label;
SELECT throws_ok($$SELECT public.convert_subsidy_to_linked(NULL, 'approved', 1, '[]', NULL, 'r', true)$$,
  '22023', 'subsidy_invalid_input', 'grammar: null item id');
SELECT throws_ok($$SELECT public.convert_subsidy_to_linked('d8500000-0000-4000-8000-000000000032', NULL, 1, '[]', NULL, 'r', true)$$,
  '22023', 'subsidy_invalid_input', 'grammar: null expected status');
SELECT throws_ok($$SELECT public.convert_subsidy_to_linked('d8500000-0000-4000-8000-000000000032', 'approved', 0, '[]', NULL, 'r', true)$$,
  '22023', 'subsidy_invalid_input', 'grammar: non-positive expected version');
SELECT throws_ok($$SELECT public.convert_subsidy_to_linked('d8500000-0000-4000-8000-000000000032', 'approved', 1, '[]', NULL, 'r', NULL)$$,
  '22023', 'subsidy_invalid_input', 'grammar: null dry-run flag');
SELECT throws_ok($$SELECT public.convert_subsidy_to_linked('d8500000-0000-4000-8000-000000000032', 'approved', 1, '[]', NULL, repeat('x', 1001), true)$$,
  '22023', 'subsidy_invalid_input', 'grammar: reason over 1000 characters');
SELECT throws_ok(format('SELECT public.convert_subsidy_to_linked(%L, %L, 1, %L::jsonb, NULL, %L, true)',
    pg_temp.item(32), 'approved',
    (SELECT jsonb_agg(jsonb_build_object('transaction_id', ('d8600000-0000-4000-8000-0000000002' || lpad(n::text, 2, '0'))::uuid,
       'expected_version', 1, 'allocated_amount', 1, 'actual_quantity', null, 'actual_unit_price', null, 'purchase_note', null))
     FROM generate_series(1, 20) AS n), '理由'),
  'P0002', 'subsidy_purchase_not_found', 'grammar: 20 entries with explicit null optional keys pass the grammar');
SELECT throws_ok(format('SELECT public.convert_subsidy_to_linked(%L, %L, 1, %L::jsonb, NULL, %L, true)',
    pg_temp.item(32), 'approved',
    (SELECT jsonb_agg(jsonb_build_object('transaction_id', ('d8600000-0000-4000-8000-0000000002' || lpad(n::text, 2, '0'))::uuid,
       'expected_version', 1, 'allocated_amount', 1)) FROM generate_series(1, 20) AS n), '理由'),
  'P0002', 'subsidy_purchase_not_found', 'grammar: 20 unknown entries reach the lookup (accepted by the grammar)');
SELECT is(pg_temp.codes(pg_temp.conv(pg_temp.item(32), '[]', true, NULL, NULL)), 'subsidy_reason_required',
  'a dry-run without a reason reports the reason blocker');
SELECT is((pg_temp.conv(pg_temp.item(32), '[]', true, NULL, NULL) ->> 'reason_required'), 'true',
  'reason_required is always true');
SELECT throws_ok($$SELECT pg_temp.conv(pg_temp.item(32), '[]', false, NULL, '   ')$$,
  '22023', 'subsidy_reason_required', 'execution with a blank reason is refused');

-- ---------------------------------------------------------------------------
-- 12. Preview binding and 15. stale versions (before any write)
-- ---------------------------------------------------------------------------
INSERT INTO pr8_state VALUES ('stale_before', pg_temp.state());
SELECT throws_ok($$SELECT pg_temp.conv(pg_temp.item(32), '[]', false,
    '{"fiscal_year_id":2097,"accounting_group_id":"d8300000-0000-4000-8000-000000000001","expenses":0,"pending":0,"income":-9999}')$$,
  '55000', 'subsidy_conversion_preview_stale', 'a different acknowledged income delta is stale');
SELECT throws_ok($$SELECT pg_temp.conv(pg_temp.item(32), '[]', false,
    '{"fiscal_year_id":2097,"accounting_group_id":"d8300000-0000-4000-8000-000000000002","expenses":0,"pending":0,"income":-10000}')$$,
  '55000', 'subsidy_conversion_preview_stale', 'a different acknowledged group is stale');
SELECT throws_ok($$SELECT public.convert_subsidy_to_linked(pg_temp.item(32), 'approved', 2, '[]',
    pg_temp.edelta(pg_temp.item(32)), '理由', false)$$,
  '55000', 'subsidy_conversion_conflict', 'a stale item version conflicts');
SELECT throws_ok($$SELECT public.convert_subsidy_to_linked(pg_temp.item(32), 'pending', 1, '[]',
    pg_temp.edelta(pg_temp.item(32)), '理由', true)$$,
  '55000', 'subsidy_conversion_conflict', 'a stale item status conflicts (dry-run too)');
SELECT throws_ok($$SELECT pg_temp.conv(pg_temp.item(4), jsonb_build_array(jsonb_build_object(
    'transaction_id', pg_temp.t(1), 'expected_version', 9, 'allocated_amount', 12000)), false)$$,
  '55000', 'subsidy_conversion_conflict', 'a stale transaction version conflicts');
SELECT is(pg_temp.state(), (SELECT value FROM pr8_state WHERE label = 'stale_before'),
  'stale previews, versions and grammar failures wrote nothing');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- 14. A forced audit failure rolls back everything
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.fail_conversion_audit() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.source = 'db_rpc' AND NEW.new_data -> '_rpc' ->> 'name' = 'convert_subsidy_to_linked' THEN
    RAISE EXCEPTION 'forced conversion audit failure';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER pr8_fail_audit BEFORE INSERT ON public.audit_logs
  FOR EACH ROW EXECUTE FUNCTION pg_temp.fail_conversion_audit();
INSERT INTO pr8_state VALUES ('audit_before', pg_temp.state());
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000002');
SELECT throws_ok($$SELECT pg_temp.conv(pg_temp.item(5), jsonb_build_array(pg_temp.tx(pg_temp.t(2), 3000)), false)$$,
  'P0001', 'forced conversion audit failure', 'an audit failure aborts the conversion');
RESET ROLE;
DROP TRIGGER pr8_fail_audit ON public.audit_logs;
SELECT is(pg_temp.state(), (SELECT value FROM pr8_state WHERE label = 'audit_before'),
  'the audit failure left no mode flip, link, revision or conversion row');

-- ---------------------------------------------------------------------------
-- 10-11. Effects and report delta
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE pr8_snap(label text PRIMARY KEY, body jsonb);
CREATE TEMP TABLE pr8_budget(label text, fy integer, accounting_group_id uuid, expenses numeric, pending numeric, income numeric);
CREATE TEMP TABLE pr8_result(label text PRIMARY KEY, body jsonb);
GRANT ALL ON pr8_snap, pr8_budget, pr8_result TO authenticated;
CREATE TEMP TABLE pr8_wallets AS
  SELECT t.financial_account_id, sum(t.amount)::bigint AS total, count(*) AS n
  FROM public.transactions AS t GROUP BY t.financial_account_id;
INSERT INTO pr8_snap SELECT 'item04', to_jsonb(si) FROM public.subsidy_items AS si WHERE si.id = pg_temp.item(4);
INSERT INTO pr8_snap SELECT 'tx01', to_jsonb(t) FROM public.transactions AS t WHERE t.id = pg_temp.t(1);
INSERT INTO pr8_snap SELECT 'siblings', jsonb_object_agg(si.id, si.version) FROM public.subsidy_items AS si
  WHERE si.id::text LIKE 'd85%' AND si.id <> pg_temp.item(4);
INSERT INTO pr8_snap SELECT 'audit_count', to_jsonb(count(*)) FROM public.audit_logs;

SET LOCAL ROLE authenticated;
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000002');
INSERT INTO pr8_budget SELECT 'before04', 2097, b.* FROM public.get_budget_usage(2097) AS b;
INSERT INTO pr8_budget SELECT 'before04', 2096, b.* FROM public.get_budget_usage(2096) AS b;
INSERT INTO pr8_result SELECT 'convert04', pg_temp.conv(pg_temp.item(4),
  jsonb_build_array(pg_temp.tx(pg_temp.t(1), 12000) || '{"actual_quantity":2,"actual_unit_price":6000,"purchase_note":"移行"}'::jsonb), false);
INSERT INTO pr8_budget SELECT 'after04', 2097, b.* FROM public.get_budget_usage(2097) AS b;
INSERT INTO pr8_budget SELECT 'after04', 2096, b.* FROM public.get_budget_usage(2096) AS b;
RESET ROLE;

SELECT is((SELECT body ->> 'applied' FROM pr8_result WHERE label = 'convert04'), 'true', 'item 4 converted with T1');
SELECT is((SELECT body -> 'report_delta' FROM pr8_result WHERE label = 'convert04'),
  '{"fiscal_year_id":2097,"accounting_group_id":"d8300000-0000-4000-8000-000000000001","expenses":-12000,"pending":0,"income":-10000,"remaining":2000}'::jsonb,
  'report delta removes the virtual expense and income');
SELECT is((SELECT body -> 'warnings' FROM pr8_result WHERE label = 'convert04'),
  '["conversion_removes_virtual_income","conversion_removes_virtual_expense","conversion_resolves_double_count","conversion_irreversible"]'::jsonb,
  'warnings for an approved item with a matching attachment');
SELECT is((SELECT body -> 'legacy_virtual' FROM pr8_result WHERE label = 'convert04'),
  '{"virtual_expense":12000,"virtual_income":10000}'::jsonb, 'legacy_virtual is reported');
SELECT is((SELECT (body ->> 'wallet_balances_unchanged') || '/' || (body -> 'item' ->> 'ledger_mode') || '/' || (body -> 'item' ->> 'version')
  FROM pr8_result WHERE label = 'convert04'), 'true/linked/2', 'result carries the linked item and its new version');
-- Item: only ledger_mode, purchase_revision, version and updated_at change.
SELECT is((SELECT to_jsonb(si) - ARRAY['ledger_mode','purchase_revision','version','updated_at']
  FROM public.subsidy_items AS si WHERE si.id = pg_temp.item(4)),
  (SELECT body - ARRAY['ledger_mode','purchase_revision','version','updated_at'] FROM pr8_snap WHERE label = 'item04'),
  'the converted item keeps every other column');
SELECT is((SELECT row(si.ledger_mode, si.purchase_revision, si.version)::text FROM public.subsidy_items AS si WHERE si.id = pg_temp.item(4)),
  (SELECT row('linked', (body ->> 'purchase_revision')::integer + 1, (body ->> 'version')::integer + 1)::text FROM pr8_snap WHERE label = 'item04'),
  'mode flips, purchase revision and version move by one');
SELECT is((SELECT to_jsonb(t) - ARRAY['subsidy_purchase_revision','version','updated_at']
  FROM public.transactions AS t WHERE t.id = pg_temp.t(1)),
  (SELECT body - ARRAY['subsidy_purchase_revision','version','updated_at'] FROM pr8_snap WHERE label = 'tx01'),
  'the attached transaction keeps amount, date, wallet, receipt, creator and approval');
SELECT is((SELECT row(t.subsidy_purchase_revision, t.version)::text FROM public.transactions AS t WHERE t.id = pg_temp.t(1)),
  (SELECT row((body ->> 'subsidy_purchase_revision')::integer + 1, (body ->> 'version')::integer + 1)::text FROM pr8_snap WHERE label = 'tx01'),
  'the attached transaction revision and version move by one');
SELECT is((SELECT body -> 'transactions' -> 0 ->> 'version_after' FROM pr8_result WHERE label = 'convert04'),
  (SELECT t.version::text FROM public.transactions AS t WHERE t.id = pg_temp.t(1)), 'version_after comes from the update');
SELECT is((SELECT jsonb_object_agg(si.id, si.version) FROM public.subsidy_items AS si
  WHERE si.id::text LIKE 'd85%' AND si.id <> pg_temp.item(4)),
  (SELECT body FROM pr8_snap WHERE label = 'siblings'), 'no other item version changed');
SELECT is((SELECT row(l.role, l.allocated_amount, l.actual_quantity, l.actual_unit_price, l.purchase_note, l.created_by)::text
  FROM public.subsidy_item_links AS l WHERE l.subsidy_item_id = pg_temp.item(4) AND l.transaction_id = pg_temp.t(1)),
  row('purchase', 12000, 2.000::numeric(12,3), 6000, '移行', 'd8000000-0000-4000-8000-000000000002'::uuid)::text,
  'one purchase link with the link fields and the actor as creator');
SELECT is((SELECT count(*) FROM public.subsidy_item_conversions AS c
  JOIN public.audit_logs AS a ON a.operation_id = c.operation_id
  WHERE c.subsidy_item_id = pg_temp.item(4) AND a.source = 'db_rpc' AND a.table_name = 'subsidy_items'
    AND a.record_id = pg_temp.item(4)::text AND a.action = 'UPDATE' AND a.actor_kind = 'user'
    AND a.changed_by = 'd8000000-0000-4000-8000-000000000002'
    AND a.new_data -> '_rpc' ->> 'name' = 'convert_subsidy_to_linked'), 1::bigint,
  'the conversion row and exactly one db_rpc audit row share the operation id');
SELECT is((SELECT row(c.classification, c.converted_by, c.reason, c.item_version_after, c.item_before ->> 'ledger_mode',
    c.id = (r.body ->> 'conversion_id')::uuid, c.operation_id = (r.body ->> 'operation_id')::uuid,
    jsonb_array_length(c.attached_transactions), c.report_delta = r.body -> 'report_delta')::text
  FROM public.subsidy_item_conversions AS c, pr8_result AS r
  WHERE c.subsidy_item_id = pg_temp.item(4) AND r.label = 'convert04'),
  row('approved_with_candidate', 'd8000000-0000-4000-8000-000000000002'::uuid, '今年度の申請を新しい管理方式へ移行',
    2, 'legacy_virtual', true, true, 1, true)::text, 'the conversion record matches the result');
SELECT is((SELECT a.new_data -> '_rpc' -> 'attached' -> 0 ->> 'version_before' FROM public.audit_logs AS a
  WHERE a.record_id = pg_temp.item(4)::text AND a.source = 'db_rpc'), '1', 'the audit row records the attached versions');
SELECT ok((SELECT a.new_data -> '_rpc' ?& ARRAY['name','reason','classification','item_before','item_after',
    'legacy_virtual','report_delta','attached','warnings','self_involved','conversion_id']
  FROM public.audit_logs AS a WHERE a.record_id = pg_temp.item(4)::text AND a.source = 'db_rpc'),
  'the audit row carries every specified _rpc key');
-- 11. Budget: before - after equals the delta for the group, other groups and FY 2096 unchanged.
SELECT is((SELECT row(a.expenses - b.expenses, a.pending - b.pending, a.income - b.income)::text
  FROM pr8_budget AS b JOIN pr8_budget AS a ON a.accounting_group_id = b.accounting_group_id AND a.fy = b.fy
  WHERE b.label = 'before04' AND a.label = 'after04' AND b.fy = 2097
    AND b.accounting_group_id = 'd8300000-0000-4000-8000-000000000001'),
  row(-12000::numeric, 0::numeric, -10000::numeric)::text, 'get_budget_usage changes by exactly the reported delta');
SELECT is((SELECT count(*) FROM pr8_budget AS b
  FULL JOIN pr8_budget AS a ON a.accounting_group_id = b.accounting_group_id AND a.fy = b.fy AND a.label = 'after04'
  WHERE b.label = 'before04' AND NOT (b.fy = 2097 AND b.accounting_group_id = 'd8300000-0000-4000-8000-000000000001')
    AND row(a.expenses, a.pending, a.income) IS DISTINCT FROM row(b.expenses, b.pending, b.income)), 0::bigint,
  'other groups and FY 2096 are unchanged');
SELECT ok(EXISTS (SELECT 1 FROM pr8_budget WHERE label = 'before04' AND fy = 2096), 'the FY 2096 fixture is visible in the budget');

-- Further conversions: approved without purchase, 未執行 with a
-- reimbursement, an item receipt with attachment, a refunded first
-- attachment, and a 受付中 item.
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000002');
INSERT INTO pr8_budget SELECT 'before_more', 2097, b.* FROM public.get_budget_usage(2097) AS b;
INSERT INTO pr8_result SELECT 'convert03', pg_temp.conv(pg_temp.item(3), '[]', false);
INSERT INTO pr8_result SELECT 'convert08', pg_temp.conv(pg_temp.item(8), jsonb_build_array(pg_temp.tx(pg_temp.t(3), 5000)), false);
INSERT INTO pr8_result SELECT 'convert05', pg_temp.conv(pg_temp.item(5), jsonb_build_array(pg_temp.tx(pg_temp.t(2), 2500)), false);
INSERT INTO pr8_result SELECT 'convert30', pg_temp.conv(pg_temp.item(30), jsonb_build_array(pg_temp.tx(pg_temp.t(17), 6000)), false);
INSERT INTO pr8_result SELECT 'convert01', pg_temp.conv(pg_temp.item(1), '[]', false);
INSERT INTO pr8_budget SELECT 'after_more', 2097, b.* FROM public.get_budget_usage(2097) AS b;
RESET ROLE;
SELECT is((SELECT string_agg(label || '=' || (body ->> 'applied'), ',' ORDER BY label) FROM pr8_result
  WHERE label IN ('convert01','convert03','convert05','convert08','convert30')),
  'convert01=true,convert03=true,convert05=true,convert08=true,convert30=true', 'five more conversions applied');
SELECT is((SELECT row(a.expenses - b.expenses, a.pending - b.pending, a.income - b.income)::text
  FROM pr8_budget AS b JOIN pr8_budget AS a ON a.accounting_group_id = b.accounting_group_id
  WHERE b.label = 'before_more' AND a.label = 'after_more' AND b.accounting_group_id = 'd8300000-0000-4000-8000-000000000001'),
  (SELECT row(sum((body -> 'report_delta' ->> 'expenses')::numeric), sum((body -> 'report_delta' ->> 'pending')::numeric),
    sum((body -> 'report_delta' ->> 'income')::numeric))::text FROM pr8_result
   WHERE label IN ('convert01','convert03','convert05','convert08','convert30')),
  'the budget change equals the sum of the reported deltas');
SELECT is((SELECT body -> 'report_delta' FROM pr8_result WHERE label = 'convert08'),
  '{"fiscal_year_id":2097,"accounting_group_id":"d8300000-0000-4000-8000-000000000001","expenses":-5000,"pending":0,"income":0,"remaining":5000}'::jsonb,
  '未執行: only the virtual expense is removed');
SELECT is((SELECT body -> 'warnings' FROM pr8_result WHERE label = 'convert05'),
  '["conversion_removes_virtual_income","conversion_legacy_receipt_retained","conversion_irreversible"]'::jsonb,
  'an item receipt is retained with a warning');
SELECT is((SELECT si.receipt_url FROM public.subsidy_items AS si WHERE si.id = pg_temp.item(5)),
  'd8000000-0000-4000-8000-000000000001/item05.jpg', 'the item receipt stays on the converted row');
SELECT is((SELECT body -> 'warnings' FROM pr8_result WHERE label = 'convert30'),
  '["conversion_removes_virtual_income","conversion_attaches_confirmed_purchase","conversion_attaches_refunded_purchase","conversion_irreversible"]'::jsonb,
  'a refunded first attachment is allowed with warnings');
SELECT is((SELECT row(t.approval_status, t.approved_by)::text FROM public.transactions AS t WHERE t.id = pg_temp.t(17)),
  row('refunded'::public.approval_status, 'd8000000-0000-4000-8000-000000000002'::uuid)::text, 'the refunded attachment keeps its approval');
SELECT is((SELECT row(si.ledger_mode, si.purchase_revision)::text FROM public.subsidy_items AS si WHERE si.id = pg_temp.item(3)),
  row('linked', 0)::text, 'no attachment: purchase_revision is unchanged');
SELECT is((SELECT body -> 'report_delta' ->> 'remaining' FROM pr8_result WHERE label = 'convert01'), '0', '受付中: delta 0');
SELECT is((SELECT body -> 'warnings' FROM pr8_result WHERE label = 'convert01'), '["conversion_irreversible"]'::jsonb,
  '受付中: only the irreversible warning');
SELECT is((SELECT count(*) FROM pr8_wallets AS w FULL JOIN (
    SELECT t.financial_account_id, sum(t.amount)::bigint AS total, count(*) AS n
    FROM public.transactions AS t GROUP BY t.financial_account_id) AS a
  ON a.financial_account_id = w.financial_account_id
  WHERE row(a.total, a.n) IS DISTINCT FROM row(w.total, w.n)), 0::bigint,
  'per-wallet transaction sums are unchanged by every conversion');
SELECT is((SELECT count(*) FROM public.subsidy_item_conversions WHERE subsidy_item_id::text LIKE 'd85%'), 6::bigint,
  'six conversion rows exist');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE source = 'db_rpc'
  AND new_data -> '_rpc' ->> 'name' = 'convert_subsidy_to_linked'), 6::bigint, 'six conversion audit rows exist');

-- ---------------------------------------------------------------------------
-- 15. Repeat after success and the unique_violation translation
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000002');
SELECT throws_ok($$SELECT public.convert_subsidy_to_linked(pg_temp.item(3), 'approved', 1, '[]',
    '{"fiscal_year_id":2097,"accounting_group_id":"d8300000-0000-4000-8000-000000000001","expenses":0,"pending":0,"income":-10000}', '理由', false)$$,
  '55000', 'subsidy_conversion_conflict', 'a retry with the old version conflicts');
SELECT is(pg_temp.codes(pg_temp.conv(pg_temp.item(3))), 'subsidy_conversion_already_linked',
  'a fresh preview reports already_linked');
SELECT is((pg_temp.conv(pg_temp.item(3)) -> 'report_delta' ->> 'income'), '0', 'a linked item has no virtual rows to remove');
SELECT throws_ok($$SELECT pg_temp.conv(pg_temp.item(3), '[]', false)$$,
  '42501', 'subsidy_conversion_already_linked', 'a fresh execution raises already_linked');
RESET ROLE;
INSERT INTO public.subsidy_item_conversions (subsidy_item_id, converted_by, reason, classification,
  item_before, item_version_after, legacy_virtual, report_delta, operation_id)
VALUES (pg_temp.item(31), 'd8000000-0000-4000-8000-000000000002', 'pre-existing', 'no_money', '{}', 2, '{}', '{}', gen_random_uuid());
INSERT INTO pr8_state VALUES ('unique_before', pg_temp.state());
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000002');
SELECT throws_ok($$SELECT pg_temp.conv(pg_temp.item(31), '[]', false)$$,
  '55000', 'subsidy_conversion_conflict', 'a pre-existing conversion row is a conflict, not a raw 23505');
RESET ROLE;
SELECT is(pg_temp.state(), (SELECT value FROM pr8_state WHERE label = 'unique_before'),
  'the unique violation rolled back the mode flip and audit');

-- ---------------------------------------------------------------------------
-- 16. Linked lifecycle after conversion
-- ---------------------------------------------------------------------------
-- 審査通過 (item 3): record purchase -> approve with receipt confirmation ->
-- filing -> grant create/confirm -> paid.
-- #183: a JWT caller can attach a receipt path only when a real Storage object exists.
INSERT INTO storage.objects (bucket_id, name, owner, metadata) VALUES
  ('receipts', 'd8000000-0000-4000-8000-000000000001/p60.jpg', NULL,
   '{"mimetype":"image/jpeg","size":1}');
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000001');
SELECT is((public.record_subsidy_purchase('d8600000-0000-4000-8000-000000000060',
    jsonb_build_object('date', '2097-06-02', 'amount', 12000, 'accounting_group_id', 'd8300000-0000-4000-8000-000000000001',
      'description', '[支援金] 移行後の購入', 'receipt_url', 'd8000000-0000-4000-8000-000000000001/p60.jpg'),
    jsonb_build_array(jsonb_build_object('subsidy_item_id', pg_temp.item(3), 'allocated_amount', 12000)),
    pg_temp.exp(pg_temp.item(3))) ->> 'approval_status'), 'pending', 'the applicant records a purchase on the converted item');
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000002');
SELECT is((public.decide_linked_purchase('d8600000-0000-4000-8000-000000000060', pg_temp.txv('d8600000-0000-4000-8000-000000000060'),
    'approve', NULL, jsonb_build_array(jsonb_build_object('subsidy_item_id', pg_temp.item(3), 'partial_purchase_confirmed', false)),
    pg_temp.exp(pg_temp.item(3)), NULL) ->> 'approval_status'), 'approved', '会計 approves and confirms the receipt');
SELECT is(pg_temp.ist(pg_temp.item(3))::text, 'receipt_received', 'the converted item reaches 領収書受領済');
SELECT is((public.set_subsidy_status(pg_temp.item(3), 'receipt_received', pg_temp.iv(pg_temp.item(3)), 'receipt_submitted',
    '支援課へ提出', NULL, false, NULL) ->> 'applied'), 'true', 'the converted item is filed');
SELECT is((public.create_subsidy_grant('d8600000-0000-4000-8000-000000000061',
    jsonb_build_object('date', '2097-07-01', 'amount', 10000, 'accounting_group_id', 'd8300000-0000-4000-8000-000000000001',
      'financial_account_id', 'd8700000-0000-4000-8000-000000000002', 'description', '支援課入金'),
    jsonb_build_array(jsonb_build_object('subsidy_item_id', pg_temp.item(3), 'allocated_amount', 10000)),
    pg_temp.exp(pg_temp.item(3))) ->> 'approval_status'), 'pending', 'a grant is registered');
SELECT is((public.confirm_subsidy_grant('d8600000-0000-4000-8000-000000000061', pg_temp.txv('d8600000-0000-4000-8000-000000000061'),
    jsonb_build_array(jsonb_build_object('subsidy_item_id', pg_temp.item(3), 'complete', true)),
    pg_temp.exp(pg_temp.item(3)), '最終入金', false, false) ->> 'approval_status'), 'received', 'the grant is confirmed');
SELECT is(pg_temp.ist(pg_temp.item(3))::text, 'paid', 'the converted item completes as 受領済');
-- 未執行 (item 8): approve -> refund of the attached 経費申請, then reopen to 審査通過.
SELECT is((public.decide_linked_purchase(pg_temp.t(3), pg_temp.txv(pg_temp.t(3)), 'approve', NULL, '[]'::jsonb,
    pg_temp.exp(pg_temp.item(8)), NULL) ->> 'approval_status'), 'approved', 'the attached reimbursement is approved');
SELECT is((public.decide_linked_purchase(pg_temp.t(3), pg_temp.txv(pg_temp.t(3)), 'refund', NULL, '[]'::jsonb,
    pg_temp.exp(pg_temp.item(8)), NULL) ->> 'approval_status'), 'refunded', 'the attached reimbursement is refunded');
SELECT is((public.set_subsidy_status(pg_temp.item(8), 'unexecuted', pg_temp.iv(pg_temp.item(8)), 'approved',
    '再開', NULL, false, NULL) ->> 'applied'), 'true', 'a converted 未執行 item can be reopened to 審査通過');
SELECT throws_ok($$SELECT public.set_subsidy_status(pg_temp.item(4), 'approved', pg_temp.iv(pg_temp.item(4)), 'pending', '戻す', NULL, false, NULL)$$,
  '42501', 'subsidy_transition_consult_required', 'O6: a converted item with a purchase cannot return to 受付中');
SELECT throws_ok($$UPDATE public.subsidy_items SET actual_amount = 1 WHERE id = 'd8500000-0000-4000-8000-000000000004'$$,
  '42501', 'subsidy_items: linked item must be changed through its RPC', 'S4 refuses a Data API 実経費額 edit after conversion');
SELECT throws_ok($$UPDATE public.transactions SET description = 'x' WHERE id = 'd8600000-0000-4000-8000-000000000001'$$,
  '42501', 'subsidy_purchase_rpc_required', 'PR5c refuses a Data API edit of the attached 経費申請');
SELECT throws_ok($$SELECT public.soft_delete_subsidy_item(pg_temp.item(4))$$,
  '42501', 'subsidy_item_linked_delete_locked', 'a converted item with an active attachment cannot be soft-deleted');
RESET ROLE;
SELECT throws_ok($$UPDATE public.subsidy_items SET ledger_mode = 'legacy_virtual' WHERE id = 'd8500000-0000-4000-8000-000000000004'$$,
  '42501', 'subsidy_items: linked item with links cannot return to legacy mode', 'S6: linked -> legacy is refused once links exist');

-- ---------------------------------------------------------------------------
-- 18. The applicant hard-deletes their own converted 受付中 item (review S1)
-- ---------------------------------------------------------------------------
SELECT is((SELECT ledger_mode FROM public.subsidy_items WHERE id = 'd8500000-0000-4000-8000-000000000001'),
  'linked', 'item 1 was converted');
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('d8000000-0000-4000-8000-000000000001');
SELECT is(pg_temp.row_count($$DELETE FROM public.subsidy_items WHERE id = 'd8500000-0000-4000-8000-000000000001'$$),
  1::bigint, 'the applicant deletes their own converted 受付中 item');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.subsidy_items WHERE id = 'd8500000-0000-4000-8000-000000000001'), 0::bigint,
  'the item row is gone');
SELECT is((SELECT count(*) FROM public.subsidy_item_conversions AS c
  JOIN public.audit_logs AS a ON a.operation_id = c.operation_id AND a.source = 'db_rpc'
  WHERE c.subsidy_item_id = 'd8500000-0000-4000-8000-000000000001'), 1::bigint,
  'the conversion record and its audit row remain after the hard delete');

UPDATE public.system_config SET value = 'false' WHERE key = 'subsidy_linked_ledger_enabled';
SELECT * FROM finish();
ROLLBACK;
