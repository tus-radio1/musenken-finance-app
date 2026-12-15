-- pgTAP: Issue #90 PR6a. Linked subsidy status lifecycle through
-- set_subsidy_status: catalog, legacy compatibility, linked matrix and
-- overlays, purchase evidence, 未執行 and reopening.
-- Spec: .claude/docs/plans/subsidy-pr6-spec.md sections 4 and 9.1.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT no_plan();

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------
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
-- Shorthand for a set_subsidy_status call on the current version.
CREATE FUNCTION pg_temp.st(
  p_id uuid, p_to public.subsidy_status, p_reason text, p_dry boolean,
  p_partial boolean DEFAULT NULL, p_amount integer DEFAULT NULL
)
RETURNS jsonb LANGUAGE sql AS $$
  SELECT public.set_subsidy_status(
    p_id,
    (SELECT si.status FROM public.subsidy_items AS si WHERE si.id = p_id),
    pg_temp.itemv(p_id), p_to, p_reason, p_amount, p_dry, p_partial);
$$;
GRANT EXECUTE ON FUNCTION pg_temp.itemv(uuid), pg_temp.txv(uuid), pg_temp.exp(uuid[]) TO authenticated;

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------
-- Users: 01 applicant A, 02 会計, 03 admin, 04 Tier 7 + 会計,
-- 05 password-pending 会計, 06 member of group G.
INSERT INTO auth.users (id, email)
SELECT ('c6000000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid,
       'pr6-life-' || n || '@example.test'
FROM generate_series(1, 6) AS n;
INSERT INTO public.profiles (id, name, student_number, grade)
SELECT u.id, 'PR6 life ' || right(u.id::text, 2), '99610' || right(u.id::text, 2), 2
FROM auth.users AS u WHERE u.id::text LIKE 'c6000000-0000-4000-8000-%'
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.accounting_groups (id, name, type) VALUES
  ('c6300000-0000-4000-8000-000000000001', 'PR6 life group G', 'general');
INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('c6100000-0000-4000-8000-000000000001', 'PR6 life member', 'general', 'c6300000-0000-4000-8000-000000000001'),
  ('c6100000-0000-4000-8000-000000000002', '会計', 'accounting', NULL),
  ('c6100000-0000-4000-8000-000000000003', 'PR6 life admin', 'admin', NULL),
  ('c6100000-0000-4000-8000-000000000004', '仮部員', 'general', NULL);
INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('c6000000-0000-4000-8000-000000000001', 'c6100000-0000-4000-8000-000000000001'),
  ('c6000000-0000-4000-8000-000000000002', 'c6100000-0000-4000-8000-000000000002'),
  ('c6000000-0000-4000-8000-000000000003', 'c6100000-0000-4000-8000-000000000003'),
  ('c6000000-0000-4000-8000-000000000004', 'c6100000-0000-4000-8000-000000000002'),
  ('c6000000-0000-4000-8000-000000000004', 'c6100000-0000-4000-8000-000000000004'),
  ('c6000000-0000-4000-8000-000000000005', 'c6100000-0000-4000-8000-000000000002'),
  ('c6000000-0000-4000-8000-000000000006', 'c6100000-0000-4000-8000-000000000001');

UPDATE public.fiscal_years SET is_current = false WHERE is_current;
INSERT INTO public.fiscal_years (year, start_date, end_date, is_current) VALUES
  (2093, DATE '2093-04-01', DATE '2094-03-31', false),
  (2094, DATE '2094-04-01', DATE '2095-03-31', true);
INSERT INTO public.financial_accounts (id, name, type, is_active, display_order) VALUES
  ('c6700000-0000-4000-8000-000000000001', 'PR6 life cash', 'cash', true, -2000);

-- Items: group G, FY 2094, applicant A, requested 10000, approved 8000.
INSERT INTO public.subsidy_items (
  id, category, term, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, approved_amount, actual_amount, receipt_url, justification,
  status, ledger_mode
)
SELECT ('c6500000-0000-4000-8000-0000000000' || lpad(v.n::text, 2, '0'))::uuid,
  'activity', 1, 'equipment', 'c6300000-0000-4000-8000-000000000001',
  'c6000000-0000-4000-8000-000000000001', 2094, 'PR6 life item ' || v.n,
  10000, 8000, v.actual, v.receipt, 'r', v.status::public.subsidy_status, v.mode
FROM (VALUES
  (1, 'approved', 'legacy_virtual', 6000, 'legacy-receipt.png'),
  (2, 'approved', 'linked', 0, NULL),
  (3, 'approved', 'linked', 0, NULL),
  (4, 'approved', 'linked', 0, NULL),
  (5, 'approved', 'linked', 0, NULL),
  (6, 'approved', 'linked', 0, NULL),
  (7, 'approved', 'linked', 0, NULL),
  (8, 'approved', 'linked', 0, NULL),
  (9, 'approved', 'linked', 0, NULL),
  (10, 'approved', 'linked', 0, NULL),
  (11, 'approved', 'linked', 0, NULL),
  (12, 'pending', 'linked', 0, NULL),
  (13, 'application_in_progress', 'legacy_virtual', 0, NULL),
  -- #215 (Q3): 受付済 / 申請中 items with purchase links may return to 受付中.
  (14, 'accounting_received', 'linked', 0, NULL),
  (15, 'application_in_progress', 'linked', 0, NULL),
  (16, 'accounting_received', 'linked', 0, NULL)
) AS v(n, status, mode, actual, receipt);

-- Purchases (expenses in G) and one grant. Created by applicant A, decided by 会計.
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, transaction_kind, approval_status, created_by,
  approved_by, approved_at, receipt_url, deleted_at
)
SELECT ('c6600000-0000-4000-8000-0000000000' || v.n)::uuid,
  DATE '2094-05-01', v.amount, 'PR6 life tx ' || v.n, 'c6300000-0000-4000-8000-000000000001', 2094,
  'c6700000-0000-4000-8000-000000000001', v.kind, v.status::public.approval_status,
  'c6000000-0000-4000-8000-000000000001',
  CASE WHEN v.status IN ('approved', 'rejected') THEN 'c6000000-0000-4000-8000-000000000002'::uuid END,
  CASE WHEN v.status IN ('approved', 'rejected') THEN now() END,
  v.receipt, CASE WHEN v.deleted THEN now() END
FROM (VALUES
  ('31', -10000, 'expense', 'approved', 'c6000000-0000-4000-8000-000000000001/t31.jpg', false),
  ('32', -1000, 'expense', 'pending', 'c6000000-0000-4000-8000-000000000001/t32.jpg', false),
  ('41', -5000, 'expense', 'rejected', 'c6000000-0000-4000-8000-000000000001/t41.jpg', false),
  ('51', -10000, 'expense', 'approved', NULL, false),
  ('61', -10000, 'expense', 'approved', 'c6000000-0000-4000-8000-000000000001/t61.jpg', false),
  ('62', -5000, 'expense', 'approved', 'c6000000-0000-4000-8000-000000000001/t62.jpg', true),
  ('71', -6000, 'expense', 'approved', 'c6000000-0000-4000-8000-000000000001/t71.jpg', false),
  ('81', -12000, 'expense', 'approved', 'c6000000-0000-4000-8000-000000000001/t81.jpg', false),
  ('91', -10000, 'expense', 'approved', 'c6000000-0000-4000-8000-000000000001/t91.jpg', false),
  ('92', -2000, 'expense', 'pending', 'c6000000-0000-4000-8000-000000000001/t92.jpg', false),
  ('93', -3000, 'expense', 'approved', 'c6000000-0000-4000-8000-000000000001/t93.jpg', false),
  ('94', 5000, 'income', 'pending', NULL, false),
  ('95', -4000, 'expense', 'approved', 'c6000000-0000-4000-8000-000000000001/t95.jpg', false),
  ('96', -2000, 'expense', 'pending', 'c6000000-0000-4000-8000-000000000001/t96.jpg', false),
  ('97', -2000, 'expense', 'pending', 'c6000000-0000-4000-8000-000000000001/t97.jpg', false),
  -- 98: a rejected grant (historical grant link, no live pending grant), so the
  -- O6 historical-grant branch is reached instead of the pending-grant rule.
  ('98', 5000, 'income', 'rejected', NULL, false),
  ('90', -3000, 'expense', 'pending', 'c6000000-0000-4000-8000-000000000001/t90.jpg', false)
) AS v(n, amount, kind, status, receipt, deleted);

INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
SELECT ('c6500000-0000-4000-8000-0000000000' || v.item)::uuid,
  ('c6600000-0000-4000-8000-0000000000' || v.tx)::uuid, v.role, v.amount,
  'c6000000-0000-4000-8000-000000000002'
FROM (VALUES
  ('03', '31', 'purchase', 10000), ('03', '32', 'purchase', 1000),
  ('04', '41', 'purchase', 5000),
  ('05', '51', 'purchase', 10000),
  ('06', '61', 'purchase', 10000), ('06', '62', 'purchase', 5000),
  ('07', '71', 'purchase', 6000),
  ('08', '81', 'purchase', 12000),
  ('09', '91', 'purchase', 10000), ('09', '92', 'purchase', 2000),
  ('10', '93', 'purchase', 3000),
  ('11', '95', 'purchase', 4000), ('11', '94', 'grant', 5000),
  ('14', '96', 'purchase', 2000),
  ('15', '97', 'purchase', 2000),
  ('16', '90', 'purchase', 3000), ('16', '98', 'grant', 5000)
) AS v(item, tx, role, amount);

SET CONSTRAINTS ALL IMMEDIATE;

-- ---------------------------------------------------------------------------
-- A. Catalog
-- ---------------------------------------------------------------------------
SELECT is(
  (SELECT count(*) FROM pg_catalog.pg_proc AS p JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname = 'set_subsidy_status'),
  1::bigint, 'exactly one set_subsidy_status overload exists'
);
SELECT ok(
  (SELECT p.prosecdef AND p.proconfig @> ARRAY['search_path=""']
     AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
     AND p.pronargs = 8 AND p.pronargdefaults = 4
     AND p.prorettype = 'jsonb'::regtype
   FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'public.set_subsidy_status(uuid,public.subsidy_status,integer,public.subsidy_status,text,integer,boolean,boolean)'::regprocedure),
  'set_subsidy_status: 8 args (4 defaulted), definer, empty search path, postgres owner, jsonb'
);
SELECT is(
  (SELECT pg_catalog.array_to_string(p.proargnames, ',') FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'public.set_subsidy_status(uuid,public.subsidy_status,integer,public.subsidy_status,text,integer,boolean,boolean)'::regprocedure),
  'p_id,p_expected_from,p_expected_version,p_to,p_reason,p_approved_amount,p_dry_run,p_partial_purchase_confirmed',
  'PR2 parameter names are kept and the new parameter is trailing'
);
SELECT ok(
  has_function_privilege('authenticated', 'public.set_subsidy_status(uuid,public.subsidy_status,integer,public.subsidy_status,text,integer,boolean,boolean)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.set_subsidy_status(uuid,public.subsidy_status,integer,public.subsidy_status,text,integer,boolean,boolean)', 'EXECUTE')
  AND NOT has_function_privilege('service_role', 'public.set_subsidy_status(uuid,public.subsidy_status,integer,public.subsidy_status,text,integer,boolean,boolean)', 'EXECUTE'),
  'only authenticated can execute set_subsidy_status'
);
SELECT ok(
  NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc AS p JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
    WHERE n.nspname = 'private'
      AND p.proname IN ('classify_linked_subsidy_status', 'subsidy_linked_receipt_evidence',
        'subsidy_linked_filing_snapshot', 'confirm_linked_item_receipt',
        'guard_subsidy_items_filing_freeze', 'guard_subsidy_item_filings_immutable')
      AND (has_function_privilege('authenticated', p.oid, 'EXECUTE')
        OR has_function_privilege('anon', p.oid, 'EXECUTE')
        OR has_function_privilege('service_role', p.oid, 'EXECUTE')
        OR pg_catalog.pg_get_userbyid(p.proowner) <> 'postgres')
  )
  AND (SELECT count(*) FROM pg_catalog.pg_proc AS p JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
       WHERE n.nspname = 'private'
         AND p.proname IN ('classify_linked_subsidy_status', 'subsidy_linked_receipt_evidence',
           'subsidy_linked_filing_snapshot', 'guard_subsidy_items_filing_freeze',
           'guard_subsidy_item_filings_immutable')) = 5,
  'PR6 private helpers exist, are owned by postgres and are not executable by API roles'
);
SELECT is(
  (SELECT pg_catalog.md5(pg_catalog.replace(p.prosrc, E'\r', '')) FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'private.classify_subsidy_status(uuid,text,public.subsidy_status,public.subsidy_status,integer,boolean,text,integer,integer,integer,text,boolean,boolean)'::regprocedure),
  'a5cf095417e5b0d56e1a75ccd3a54595', 'the PR2 legacy classifier body is byte-identical (line endings normalised)'
);
SELECT is((SELECT value FROM public.system_config WHERE key = 'subsidy_linked_ledger_enabled'), 'false',
  'the linked ledger flag stays false');

-- ---------------------------------------------------------------------------
-- B. Compatibility with the deployed (PR5b) app: seven named parameters
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000002');
SELECT is(
  (public.set_subsidy_status(
    p_id => 'c6500000-0000-4000-8000-000000000013',
    p_expected_from => 'application_in_progress',
    p_expected_version => 1,
    p_to => 'approved',
    p_reason => NULL,
    p_approved_amount => 7000,
    p_dry_run => true
  ) ->> 'can_execute'),
  'true', 'old seven-argument named call (dry-run) resolves to the new function'
);
SELECT is(
  (public.set_subsidy_status(
    p_id => 'c6500000-0000-4000-8000-000000000013',
    p_expected_from => 'application_in_progress',
    p_expected_version => 1,
    p_to => 'approved',
    p_approved_amount => 7000,
    p_dry_run => false
  ) ->> 'applied'),
  'true', 'old named call without p_reason executes (supabase-js drops undefined keys)'
);
SELECT is(
  (SELECT status::text || '/' || approved_amount::text || '/' || version::text
   FROM public.subsidy_items WHERE id = 'c6500000-0000-4000-8000-000000000013'),
  'approved/7000/2', 'legacy execution persisted status, amount and one version bump'
);
SELECT ok(
  NOT (public.set_subsidy_status(
    p_id => 'c6500000-0000-4000-8000-000000000013', p_expected_from => 'approved',
    p_expected_version => 2, p_to => 'unexecuted', p_reason => 'x', p_dry_run => true
  ) ?| ARRAY['linked']) ,
  'legacy results carry no linked object'
);
SELECT ok(
  NOT ((public.set_subsidy_status(
    'c6500000-0000-4000-8000-000000000013', 'approved', 2, 'unexecuted', 'x', NULL, true
  ) -> 'effects') ? 'filing_snapshot'),
  'legacy effects carry no filing_snapshot key'
);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status('c6500000-0000-4000-8000-000000000001', 'approved', 1,
      'receipt_received', NULL, NULL, true, true)$$,
  '22023', 'subsidy_invalid_input', 'p_partial_purchase_confirmed on a legacy item is invalid'
);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status('c6500000-0000-4000-8000-000000000002', 'approved', 1,
      'unexecuted', 'x', NULL, true, false)$$,
  '22023', 'subsidy_invalid_input', 'p_partial_purchase_confirmed with a non-receipt target is invalid'
);
RESET ROLE;

-- Legacy dry-run results are exactly the PR2 classifier output for every target.
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000002');
CREATE TEMP TABLE pr6_legacy_rpc ON COMMIT DROP AS
SELECT target.status AS to_status,
  public.set_subsidy_status('c6500000-0000-4000-8000-000000000001', 'approved', 1,
    target.status, 'reason', NULL::integer, true) AS result
FROM pg_catalog.unnest(pg_catalog.enum_range(NULL::public.subsidy_status)) AS target(status);
RESET ROLE;
SELECT is(
  (SELECT count(*) FROM pr6_legacy_rpc AS r
   WHERE r.result IS DISTINCT FROM pg_catalog.jsonb_set(
     private.classify_subsidy_status(
       'c6500000-0000-4000-8000-000000000001', 'legacy_virtual', 'approved', r.to_status, 1,
       false, 'legacy-receipt.png', 6000, 8000, NULL, 'reason', false, false),
     '{dry_run}', 'true'::jsonb, true)),
  0::bigint, 'legacy RPC dry-run equals the unchanged PR2 classifier for all 10 targets'
);

-- ---------------------------------------------------------------------------
-- C. Linked matrix: 100 pairs x {no links, links, filing-locked, grant link}
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE pr6_codes(code text PRIMARY KEY, status public.subsidy_status, ord integer) ON COMMIT DROP;
INSERT INTO pr6_codes VALUES
  ('P', 'pending', 1), ('A', 'accounting_received', 2), ('I', 'application_in_progress', 3),
  ('R', 'rejected', 4), ('X', 'application_rejected', 5), ('V', 'approved', 6),
  ('C', 'receipt_received', 7), ('S', 'receipt_submitted', 8), ('U', 'unexecuted', 9),
  ('D', 'paid', 10);
-- Spec 4.3 base matrix, row = from, columns P A I R X V C S U D.
CREATE TEMP TABLE pr6_base(from_code text PRIMARY KEY, cells text) ON COMMIT DROP;
INSERT INTO pr6_base VALUES
  ('P', 'N A W F W W K K W L'),
  ('A', 'W N A A W W K K W L'),
  ('I', 'W W N F A A K K W L'),
  ('R', 'W W W N W W K K W L'),
  ('X', 'W W W F N W K K W L'),
  ('V', 'W W W F W N A W A L'),
  ('C', 'W W W F W W N A A L'),
  ('S', 'K K K F K W W N W L'),
  ('U', 'W W W F W W W W N L'),
  ('D', 'L L L F L L L L L N');
CREATE TEMP TABLE pr6_scenarios(name text, link_count integer, locked boolean, grants integer) ON COMMIT DROP;
INSERT INTO pr6_scenarios VALUES
  ('no links', 0, false, 0), ('links', 1, false, 0), ('filing-locked', 1, true, 0), ('grant', 1, false, 1);

CREATE TEMP TABLE pr6_matrix ON COMMIT DROP AS
WITH pairs AS (
  SELECT s.name, s.link_count, s.locked, s.grants,
    f.code AS f, t.code AS t, f.status AS from_status, t.status AS to_status,
    pg_catalog.split_part(b.cells, ' ', t.ord) AS cell
  FROM pr6_scenarios AS s
  CROSS JOIN pr6_codes AS f
  CROSS JOIN pr6_codes AS t
  JOIN pr6_base AS b ON b.from_code = f.code
)
SELECT p.*,
  private.classify_linked_subsidy_status(
    'c6500000-0000-4000-8000-000000000002', p.from_status, p.to_status, 3, p.locked,
    8000, NULL, 'matrix reason', false, false, NULL,
    pg_catalog.jsonb_build_object(
      'purchase_link_count', p.link_count, 'confirmed_count', 1, 'confirmed_total', 10000,
      'pending_count', 0, 'invalid_count', 0, 'rejected_count', 0, 'requested_amount', 10000,
      'approved_amount', 8000, 'partial_purchase', false, 'live_purchase_count', 1),
    p.grants, 0, 1) AS result,
  CASE
    WHEN p.f = p.t THEN 'allow/'
    WHEN p.t = 'R' AND p.f <> 'A' THEN 'forbidden/subsidy_rejected_from_invalid'
    WHEN p.t = 'D' THEN 'consult/subsidy_grant_rpc_required'
    WHEN p.f = 'D' THEN 'consult/subsidy_transition_consult_required'
    WHEN p.locked AND p.t IN ('P', 'A', 'I', 'R', 'X') THEN 'consult/subsidy_transition_consult_required'
    WHEN p.f IN ('P', 'A', 'I', 'R', 'X') AND p.t IN ('C', 'S') THEN 'consult/subsidy_transition_consult_required'
    -- O6 (#215 Q3): a move back to 受付中 is consult once purchases are linked,
    -- except from 受付済 / 申請中, where purchase links alone are tolerated.
    WHEN p.t = 'P' AND p.link_count > 0 AND p.f NOT IN ('A', 'I') THEN 'consult/subsidy_transition_consult_required'
    WHEN p.cell IN ('N', 'A') THEN 'allow/'
    WHEN p.cell = 'W' THEN 'warn/'
    WHEN p.cell = 'K' THEN 'consult/subsidy_transition_consult_required'
    WHEN p.cell = 'L' THEN 'consult/linked_lifecycle_not_available'
    ELSE 'forbidden/subsidy_rejected_from_invalid'
  END AS expected
FROM pairs AS p;

SELECT is((SELECT count(*) FROM pr6_matrix), 400::bigint, 'the linked matrix covers 400 cases');
SELECT is(
  (SELECT pg_catalog.string_agg(m.name || ' ' || m.f || '->' || m.t || ': ' ||
      (m.result ->> 'class') || '/' || COALESCE(m.result -> 'blockers' -> 0 ->> 'code', '') ||
      ' (want ' || m.expected || ')', '; ')
   FROM pr6_matrix AS m
   WHERE (m.result ->> 'class') || '/' || COALESCE(m.result -> 'blockers' -> 0 ->> 'code', '')
     IS DISTINCT FROM m.expected),
  NULL, 'every linked pair matches the spec matrix and overlays O1/O2/O4/O5/O6'
);
SELECT is(
  (SELECT count(*) FROM pr6_matrix AS m
   WHERE (m.result ->> 'can_execute')::boolean IS DISTINCT FROM (m.result ->> 'class' IN ('allow', 'warn'))),
  0::bigint, 'with evidence, reason and amount present every allow/warn case is executable'
);
SELECT is(
  (SELECT count(*) FROM pr6_matrix AS m
   WHERE m.f <> m.t AND (m.result ->> 'class') = 'warn'
     AND (m.result ->> 'reason_required')::boolean IS NOT TRUE),
  0::bigint, 'every linked warn transition requires a reason'
);
SELECT is(
  (SELECT count(*) FROM pr6_matrix AS m
   WHERE m.result -> 'warnings' @> '["legacy_ledger_recalculated"]'::jsonb
      OR m.result -> 'warnings' @> '["legacy_subsidy_income_removed"]'::jsonb
      OR m.result -> 'warnings' @> '["legacy_expense_may_disappear"]'::jsonb),
  0::bigint, 'linked results never emit legacy_* warning keys'
);
SELECT is(
  (SELECT count(*) FROM pr6_matrix AS m WHERE m.f = 'V' AND m.t = 'U' AND m.name = 'links'
     AND (m.result ->> 'reason_required')::boolean),
  1::bigint, 'entry into unexecuted requires a reason even though it is allow-class'
);

-- Overlays and evidence rules in isolation.
CREATE FUNCTION pg_temp.cls(
  p_from public.subsidy_status, p_to public.subsidy_status,
  p_locked boolean DEFAULT false, p_links integer DEFAULT 1, p_grants integer DEFAULT 0,
  p_confirmed integer DEFAULT 1, p_total integer DEFAULT 10000, p_pending integer DEFAULT 0,
  p_invalid integer DEFAULT 0, p_ack boolean DEFAULT NULL, p_amount integer DEFAULT NULL,
  p_reason text DEFAULT 'r'
)
RETURNS jsonb LANGUAGE sql AS $$
  SELECT private.classify_linked_subsidy_status(
    'c6500000-0000-4000-8000-000000000002', p_from, p_to, 3, p_locked, 8000, p_amount, p_reason,
    false, false, p_ack,
    jsonb_build_object('purchase_link_count', p_links, 'confirmed_count', p_confirmed,
      'confirmed_total', p_total, 'pending_count', p_pending, 'invalid_count', p_invalid,
      'rejected_count', 0, 'requested_amount', 10000, 'approved_amount', 8000,
      'partial_purchase', p_total < 10000, 'live_purchase_count', p_confirmed + p_pending),
    p_grants, 0, 1);
$$;
CREATE FUNCTION pg_temp.verdict(p jsonb) RETURNS text LANGUAGE sql AS $$
  SELECT (p ->> 'class') || '/' || (p ->> 'can_execute') || '/' ||
    COALESCE((SELECT string_agg(b ->> 'code', ',' ORDER BY ord)
              FROM jsonb_array_elements(p -> 'blockers') WITH ORDINALITY AS x(b, ord)), '');
$$;
SELECT is(pg_temp.verdict(pg_temp.cls('approved', 'unexecuted', p_grants => 1)),
  'allow/true/', 'a grant-link count alone no longer overlays every lifecycle transition');
SELECT is(pg_temp.verdict(pg_temp.cls('approved', 'accounting_received', p_locked => true)),
  'consult/false/subsidy_transition_consult_required', 'O2: filing-locked item cannot reopen to 受付済');
SELECT is(pg_temp.verdict(pg_temp.cls('accounting_received', 'rejected', p_locked => true)),
  'consult/false/subsidy_transition_consult_required', 'O2: filing-locked A to R is consult, not allow');
SELECT is(pg_temp.verdict(pg_temp.cls('receipt_submitted', 'approved', p_locked => true, p_amount => 9000)),
  'consult/false/subsidy_transition_consult_required', 'O3: filed item cannot change the reported approved amount');
SELECT is(pg_temp.verdict(pg_temp.cls('receipt_submitted', 'approved', p_locked => true, p_amount => 8000)),
  'warn/true/', 'O3: the same approved amount is fine');
SELECT is(pg_temp.verdict(pg_temp.cls('receipt_submitted', 'approved', p_locked => true)),
  'warn/true/', 'O3: no amount means the stored amount');
SELECT is(pg_temp.verdict(pg_temp.cls('approved', 'paid')),
  'consult/false/subsidy_grant_rpc_required', 'status-only entry into paid requires the grant RPC');
SELECT is(pg_temp.verdict(pg_temp.cls('application_in_progress', 'receipt_received')),
  'consult/false/subsidy_transition_consult_required', 'O5: pre-approval skip into a receipt stage is consult');
SELECT is(pg_temp.verdict(pg_temp.cls('approved', 'pending', p_links => 1)),
  'consult/false/subsidy_transition_consult_required', 'O6: an item with purchase links cannot reopen to 受付中');
SELECT is(pg_temp.verdict(pg_temp.cls('approved', 'pending', p_links => 0)),
  'warn/true/', 'O6: without purchase links V to P stays warn');
SELECT is(pg_temp.verdict(pg_temp.cls('accounting_received', 'pending', p_links => 1)),
  'warn/true/', 'O6 (#215): A to P with purchase links is warn and executable with a reason');
SELECT is(pg_temp.verdict(pg_temp.cls('application_in_progress', 'pending', p_links => 1)),
  'warn/true/', 'O6 (#215): I to P with purchase links is warn and executable with a reason');
SELECT is(pg_temp.verdict(pg_temp.cls('accounting_received', 'pending', p_links => 1, p_reason => NULL)),
  'warn/false/subsidy_reason_required', 'O6 (#215): A to P with purchase links needs a reason');
SELECT is(pg_temp.verdict(pg_temp.cls('application_in_progress', 'pending', p_links => 1, p_reason => NULL)),
  'warn/false/subsidy_reason_required', 'O6 (#215): I to P with purchase links needs a reason');
SELECT is(
  (SELECT string_agg(f.status::text || ': ' || pg_temp.verdict(pg_temp.cls(f.status, 'pending', p_links => 1)), '; ' ORDER BY f.status::text)
   FROM unnest(ARRAY['approved', 'receipt_received', 'unexecuted', 'rejected', 'application_rejected']::public.subsidy_status[]) AS f(status)
   WHERE pg_temp.verdict(pg_temp.cls(f.status, 'pending', p_links => 1))
     IS DISTINCT FROM 'consult/false/subsidy_transition_consult_required'),
  NULL, 'O6 (#215): every source at or after 審査通過, and terminal sources, stay consult with purchase links');
SELECT is(pg_temp.verdict(pg_temp.cls('approved', 'receipt_received', p_confirmed => 0, p_total => 0)),
  'allow/false/subsidy_purchase_confirmation_incomplete,subsidy_purchase_partial_confirmation_required',
  'V to C without evidence keeps allow-class and reports blockers');
SELECT is(pg_temp.verdict(pg_temp.cls('approved', 'receipt_received', p_pending => 1)),
  'allow/false/subsidy_purchase_confirmation_incomplete', 'a pending sibling blocks V to C');
SELECT is(pg_temp.verdict(pg_temp.cls('approved', 'receipt_submitted', p_invalid => 1)),
  'consult/false/subsidy_transition_consult_required,subsidy_purchase_confirmation_incomplete',
  'skip V to S without evidence becomes consult with the evidence blocker');
SELECT is(pg_temp.verdict(pg_temp.cls('approved', 'receipt_submitted')),
  'warn/true/', 'skip V to S with evidence is warn');
SELECT is(pg_temp.verdict(pg_temp.cls('unexecuted', 'receipt_received', p_total => 6000)),
  'consult/false/subsidy_transition_consult_required,subsidy_purchase_partial_confirmation_required',
  'skip U to C with a missing partial acknowledgement is consult');
SELECT is(pg_temp.verdict(pg_temp.cls('unexecuted', 'receipt_received', p_total => 6000, p_ack => true)),
  'warn/true/', 'skip U to C with the acknowledgement is warn');
SELECT is(pg_temp.verdict(pg_temp.cls('receipt_received', 'receipt_submitted', p_total => 6000)),
  'allow/true/', 'C to S needs no new acknowledgement (given at entry into C)');
SELECT is(pg_temp.verdict(pg_temp.cls('receipt_submitted', 'receipt_received', p_locked => true, p_total => 6000)),
  'warn/false/subsidy_purchase_partial_confirmation_required',
  'S to C re-entry into C needs the partial acknowledgement again');
SELECT is((pg_temp.cls('receipt_received', 'receipt_submitted', p_total => 6000) -> 'warnings'),
  '["linked_purchases_preserved","partial_purchase","filing_lock_set","filing_snapshot_recorded"]'::jsonb,
  'filing warnings in deterministic order');
SELECT is((pg_temp.cls('receipt_submitted', 'unexecuted', p_locked => true) -> 'warnings'),
  '["linked_purchases_preserved","filing_lock_retained","linked_purchases_counted_as_group_expense"]'::jsonb,
  'S to U keeps the lock and reports it');
SELECT is((pg_temp.cls('approved', 'unexecuted', p_pending => 1) -> 'warnings'),
  '["linked_purchases_preserved","linked_purchases_counted_as_group_expense","linked_pending_purchases_remain"]'::jsonb,
  'V to U with a pending purchase warns about it');
SELECT is((pg_temp.cls('receipt_received', 'receipt_submitted') -> 'effects'),
  '{"transactions":"unchanged","amount_fields":"preserved","receipt_fields":"preserved","filing_locked_before":false,"filing_locked_after":true,"legacy_ledger_may_change":false,"filing_snapshot":"created"}'::jsonb,
  'filing effects: lock set, snapshot created, transactions unchanged');
SELECT is(pg_temp.verdict(pg_temp.cls('approved', 'unexecuted', p_reason => NULL)),
  'allow/false/subsidy_reason_required', 'entry into unexecuted without a reason is blocked');
SELECT is(pg_temp.verdict(pg_temp.cls('accounting_received', 'pending', p_links => 0, p_reason => NULL)),
  'warn/false/subsidy_reason_required', 'linked warn without a reason is blocked');

-- ---------------------------------------------------------------------------
-- D. Purchase evidence through the RPC (real fixtures, 会計)
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000002');
SELECT is(pg_temp.verdict(pg_temp.st('c6500000-0000-4000-8000-000000000002', 'receipt_received', NULL, true)),
  'allow/false/subsidy_purchase_confirmation_incomplete,subsidy_purchase_partial_confirmation_required',
  'no purchase: V to C reports incomplete confirmation');
SELECT throws_ok(
  $$SELECT pg_temp.st('c6500000-0000-4000-8000-000000000002', 'receipt_received', NULL, false)$$,
  '22023', 'subsidy_purchase_confirmation_incomplete', 'blocked execution raises the first blocker');
SELECT is(pg_temp.verdict(pg_temp.st('c6500000-0000-4000-8000-000000000003', 'receipt_received', NULL, true)),
  'allow/false/subsidy_purchase_confirmation_incomplete', 'pending sibling purchase blocks V to C');
SELECT is((pg_temp.st('c6500000-0000-4000-8000-000000000003', 'receipt_received', NULL, true) -> 'linked'),
  '{"purchase_link_count":2,"confirmed_count":1,"confirmed_total":10000,"pending_count":1,"invalid_count":1,"rejected_count":0,"requested_amount":10000,"approved_amount":8000,"partial_purchase":false,"partial_acknowledgement_required":false,"grant_link_count":0,"received_total":0,"confirmed_grant_count":0,"pending_grant_count":0,"pending_grant_total":0,"correction_in_progress":false,"historical_grant_link_count":0,"filing_count":0,"next_filing_no":1}'::jsonb,
  'the linked result preserves current purchase evidence and adds grant aggregates');
SELECT is(pg_temp.verdict(pg_temp.st('c6500000-0000-4000-8000-000000000004', 'receipt_received', NULL, true)),
  'allow/false/subsidy_purchase_confirmation_incomplete,subsidy_purchase_partial_confirmation_required',
  'rejected-only purchases are never evidence');
SELECT is((pg_temp.st('c6500000-0000-4000-8000-000000000004', 'receipt_received', NULL, true) -> 'linked' ->> 'rejected_count'),
  '1', 'rejected purchases are counted as history');
SELECT is(pg_temp.verdict(pg_temp.st('c6500000-0000-4000-8000-000000000005', 'receipt_received', NULL, true)),
  'allow/false/subsidy_purchase_confirmation_incomplete', 'a confirmed purchase without receipt is invalid');
SELECT is(((pg_temp.st('c6500000-0000-4000-8000-000000000006', 'receipt_received', NULL, true) -> 'linked')
            - 'requested_amount' - 'approved_amount' - 'grant_link_count' - 'received_total'
            - 'confirmed_grant_count' - 'pending_grant_count' - 'pending_grant_total'
            - 'correction_in_progress' - 'historical_grant_link_count'
            - 'filing_count' - 'next_filing_no'),
  '{"purchase_link_count":2,"confirmed_count":1,"confirmed_total":10000,"pending_count":0,"invalid_count":0,"rejected_count":0,"partial_purchase":false,"partial_acknowledgement_required":false}'::jsonb,
  'a deleted purchase counts as a link but never as evidence');
SELECT is(pg_temp.verdict(pg_temp.st('c6500000-0000-4000-8000-000000000006', 'receipt_received', NULL, true)),
  'allow/true/', 'live confirmed evidence covering the request is executable');
SELECT is(pg_temp.verdict(pg_temp.st('c6500000-0000-4000-8000-000000000007', 'receipt_received', NULL, true)),
  'allow/false/subsidy_purchase_partial_confirmation_required', 'a partial purchase needs the acknowledgement');
SELECT is((pg_temp.st('c6500000-0000-4000-8000-000000000007', 'receipt_received', NULL, true) -> 'blockers' -> 0 ->> 'field'),
  'partial_purchase_confirmed', 'the partial blocker names its field');
SELECT throws_ok(
  $$SELECT pg_temp.st('c6500000-0000-4000-8000-000000000007', 'receipt_received', NULL, false)$$,
  '22023', 'subsidy_purchase_partial_confirmation_required', 'partial execution without acknowledgement is refused');
SELECT throws_ok(
  $$SELECT pg_temp.st('c6500000-0000-4000-8000-000000000007', 'receipt_received', NULL, false, false)$$,
  '22023', 'subsidy_purchase_partial_confirmation_required', 'an explicit false acknowledgement is refused');
SELECT is(pg_temp.verdict(pg_temp.st('c6500000-0000-4000-8000-000000000007', 'receipt_received', NULL, true, true)),
  'allow/true/', 'the acknowledgement makes the partial V to C executable');
SELECT is(pg_temp.verdict(pg_temp.st('c6500000-0000-4000-8000-000000000008', 'receipt_received', NULL, true)),
  'allow/true/', 'a purchase above the request needs no acknowledgement');
SELECT throws_ok(
  $$SELECT pg_temp.st('c6500000-0000-4000-8000-000000000002', 'approved', 'x', true, true)$$,
  '22023', 'subsidy_invalid_input', 'p_partial_purchase_confirmed outside C/S targets is invalid on linked items too');
RESET ROLE;

-- Wrong-sign link (impossible under the PR4 invariants) is crafted inside a
-- savepoint with deferred constraints, observed, and rolled back.
SAVEPOINT pr6_wrong_sign;
SET CONSTRAINTS ALL DEFERRED;
-- #183: this crafted fixture is written as the migration owner, so drop the
-- end-user claims left by the previous act() (the savepoint rollback restores them).
SELECT set_config('request.jwt.claims', '', true);
INSERT INTO public.transactions (id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, transaction_kind, approval_status, created_by, approved_by, approved_at, receipt_url)
VALUES ('c6600000-0000-4000-8000-000000000099', '2094-05-02', 100, 'wrong sign',
  'c6300000-0000-4000-8000-000000000001', 2094, 'c6700000-0000-4000-8000-000000000001', 'income', 'approved',
  'c6000000-0000-4000-8000-000000000001', 'c6000000-0000-4000-8000-000000000002', now(), 'x/y.jpg');
INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
VALUES ('c6500000-0000-4000-8000-000000000008', 'c6600000-0000-4000-8000-000000000099', 'purchase', 100,
  'c6000000-0000-4000-8000-000000000002');
SELECT is((private.subsidy_linked_receipt_evidence('c6500000-0000-4000-8000-000000000008') ->> 'invalid_count'),
  '1', 'a confirmed purchase link with the wrong sign is invalid evidence');
ROLLBACK TO SAVEPOINT pr6_wrong_sign;
SET CONSTRAINTS ALL IMMEDIATE;

-- ---------------------------------------------------------------------------
-- E. Execution: V -> C (partial), C -> U, U -> V reopen, V -> U with links
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE pr6_tx_before ON COMMIT DROP AS
SELECT pg_catalog.jsonb_agg(pg_catalog.to_jsonb(t) ORDER BY t.id) AS rows
FROM public.transactions AS t WHERE t.id::text LIKE 'c6600000-%';
CREATE TEMP TABLE pr6_links_before ON COMMIT DROP AS
SELECT pg_catalog.jsonb_agg(pg_catalog.to_jsonb(l) ORDER BY l.id) AS rows
FROM public.subsidy_item_links AS l WHERE l.transaction_id::text LIKE 'c6600000-%';
CREATE FUNCTION pg_temp.usage() RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE((SELECT u.expenses || '/' || u.pending || '/' || u.income
    FROM public.get_budget_usage(2094) AS u
    WHERE u.accounting_group_id = 'c6300000-0000-4000-8000-000000000001'), '0/0/0');
$$;
GRANT EXECUTE ON FUNCTION pg_temp.usage() TO authenticated;
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000002');
CREATE TEMP TABLE pr6_usage_before ON COMMIT DROP AS SELECT pg_temp.usage() AS v;

SELECT is((pg_temp.st('c6500000-0000-4000-8000-000000000007', 'receipt_received', NULL, false, true) ->> 'applied'),
  'true', 'partial V to C executes with the acknowledgement');
SELECT is((SELECT status::text || '/' || version::text || '/' || filing_locked::text
           FROM public.subsidy_items WHERE id = 'c6500000-0000-4000-8000-000000000007'),
  'receipt_received/2/false', 'V to C: one version bump, no filing lock');
SELECT ok(EXISTS (
    SELECT 1 FROM public.audit_logs
    WHERE record_id = 'c6500000-0000-4000-8000-000000000007' AND source = 'db_rpc'
      AND new_data -> '_rpc' ->> 'name' = 'set_subsidy_status'
      AND new_data -> '_rpc' ->> 'ledger_mode' = 'linked'
      AND new_data -> '_rpc' ->> 'partial_purchase_confirmed' = 'true'
      AND new_data -> '_rpc' -> 'evidence' ->> 'confirmed_total' = '6000'
      AND new_data -> '_rpc' ? 'filing_id' AND new_data -> '_rpc' -> 'filing_id' = 'null'::jsonb
      AND operation_id IS NOT NULL),
  'linked RPC audit records mode, evidence and the acknowledgement');
SELECT is((pg_temp.st('c6500000-0000-4000-8000-000000000007', 'unexecuted', '購入を取りやめ', false) ->> 'applied'),
  'true', 'C to U executes with a reason');
SELECT is((pg_temp.st('c6500000-0000-4000-8000-000000000007', 'approved', '再開', false) -> 'warnings'),
  '["linked_purchases_preserved"]'::jsonb, 'U to V reopens with the existing purchases');
SELECT is((SELECT status::text || '/' || version::text FROM public.subsidy_items
           WHERE id = 'c6500000-0000-4000-8000-000000000007'),
  'approved/4', 'reopened item is approved again');

SELECT is((pg_temp.st('c6500000-0000-4000-8000-000000000009', 'unexecuted', '未執行', true) -> 'warnings'),
  '["linked_purchases_preserved","linked_purchases_counted_as_group_expense","linked_pending_purchases_remain"]'::jsonb,
  'V to U preview reports group-expense treatment and the pending purchase');
SELECT is((pg_temp.st('c6500000-0000-4000-8000-000000000009', 'unexecuted', '未執行', false) ->> 'applied'),
  'true', 'V to U executes for an item with purchases');
SELECT is(pg_temp.usage(), (SELECT v FROM pr6_usage_before), '未執行 moves no budget usage number');
RESET ROLE;
SELECT is(
  (SELECT pg_catalog.jsonb_agg(pg_catalog.to_jsonb(t) ORDER BY t.id) FROM public.transactions AS t
   WHERE t.id::text LIKE 'c6600000-%'),
  (SELECT rows FROM pr6_tx_before), 'linked transitions leave every transaction byte-identical');
SELECT is(
  (SELECT pg_catalog.jsonb_agg(pg_catalog.to_jsonb(l) ORDER BY l.id) FROM public.subsidy_item_links AS l
   WHERE l.transaction_id::text LIKE 'c6600000-%'),
  (SELECT rows FROM pr6_links_before), 'linked transitions leave every link byte-identical');

-- A pending purchase of a 未執行 item stays decidable (approval allowed on U).
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000002');
SELECT is((public.decide_linked_purchase('c6600000-0000-4000-8000-000000000092',
    pg_temp.txv('c6600000-0000-4000-8000-000000000092'), 'approve', NULL, '[]'::jsonb,
    pg_temp.exp('c6500000-0000-4000-8000-000000000009'), NULL) ->> 'approval_status'),
  'approved', 'a pending purchase of an unexecuted item can still be approved');
SELECT is(pg_temp.verdict(pg_temp.st('c6500000-0000-4000-8000-000000000009', 'receipt_received', '再開して受領', true)),
  'warn/true/', 'skip U to C with full evidence is warn and executable');
SELECT is(pg_temp.verdict(pg_temp.st('c6500000-0000-4000-8000-000000000009', 'receipt_submitted', '再開して提出', true)),
  'warn/true/', 'skip U to S with full evidence is warn and executable');

-- O6 and warn reopen with purchases; O1 with a pending grant; O5 via the RPC.
SELECT throws_ok(
  $$SELECT pg_temp.st('c6500000-0000-4000-8000-000000000010', 'pending', '戻す', false)$$,
  '42501', 'subsidy_transition_consult_required', 'an item with purchase links cannot move back to 受付中');
SELECT is((pg_temp.st('c6500000-0000-4000-8000-000000000010', 'accounting_received', '差し戻し', false) -> 'warnings'),
  '["linked_purchases_preserved","reopen_item"]'::jsonb, 'moving back to 受付済 is warn and keeps the purchases');
SELECT throws_ok(
  $$SELECT pg_temp.st('c6500000-0000-4000-8000-000000000011', 'unexecuted', '未執行', false)$$,
  '42501', 'subsidy_pending_grant_requires_cancel', 'a live pending grant must be cancelled before a status change');
SELECT is((pg_temp.st('c6500000-0000-4000-8000-000000000011', 'unexecuted', '未執行', true) -> 'linked' ->> 'grant_link_count'),
  '1', 'the grant link is reported in the linked object');
SELECT is(pg_temp.verdict(pg_temp.st('c6500000-0000-4000-8000-000000000012', 'receipt_received', NULL, true)),
  'consult/false/subsidy_transition_consult_required', 'pre-approval skip into a receipt stage is consult through the RPC');
SELECT is((pg_temp.st('c6500000-0000-4000-8000-000000000012', 'accounting_received', NULL, false) ->> 'applied'),
  'true', 'linked P to A is allow-class and executes without a reason');
SELECT throws_ok(
  $$SELECT public.set_subsidy_status('c6500000-0000-4000-8000-000000000012', 'pending', 1,
      'accounting_received', NULL, NULL, false)$$,
  '55000', 'subsidy_status_conflict', 'stale expected status/version on a linked item conflicts');

-- #215 Q3: 受付済 / 申請中 -> 受付中 with a pending linked purchase.
CREATE TEMP TABLE pr6_o6_before ON COMMIT DROP AS
SELECT (SELECT pg_catalog.jsonb_agg(pg_catalog.to_jsonb(l) ORDER BY l.id) FROM public.subsidy_item_links AS l
        WHERE l.subsidy_item_id IN ('c6500000-0000-4000-8000-000000000014', 'c6500000-0000-4000-8000-000000000015')) AS links,
       (SELECT pg_catalog.jsonb_agg(pg_catalog.to_jsonb(t) ORDER BY t.id) FROM public.transactions AS t
        WHERE t.id IN ('c6600000-0000-4000-8000-000000000096', 'c6600000-0000-4000-8000-000000000097')) AS txs;
SELECT is(pg_temp.verdict(pg_temp.st('c6500000-0000-4000-8000-000000000014', 'pending', NULL, true)),
  'warn/false/subsidy_reason_required', 'A to P with a purchase link: preview needs a reason');
SELECT is((pg_temp.st('c6500000-0000-4000-8000-000000000014', 'pending', '申請内容の修正', true) -> 'warnings'),
  '["linked_purchases_preserved","reopen_item"]'::jsonb, 'A to P with a purchase link: preview warns, links are preserved');
SELECT throws_ok(
  $$SELECT public.set_subsidy_status('c6500000-0000-4000-8000-000000000014', 'accounting_received',
      pg_temp.itemv('c6500000-0000-4000-8000-000000000014'), 'pending', NULL, NULL, false)$$,
  '22023', 'subsidy_reason_required', 'A to P with a purchase link is refused without a reason');
SELECT is((pg_temp.st('c6500000-0000-4000-8000-000000000014', 'pending', '申請内容の修正', false) ->> 'applied'),
  'true', 'A to P with a purchase link executes with a reason');
SELECT is((pg_temp.st('c6500000-0000-4000-8000-000000000015', 'pending', '申請内容の修正', false) ->> 'applied'),
  'true', 'I to P with a purchase link executes with a reason');
SELECT is(
  (SELECT string_agg(si.status::text, ',' ORDER BY si.id) FROM public.subsidy_items AS si
   WHERE si.id IN ('c6500000-0000-4000-8000-000000000014', 'c6500000-0000-4000-8000-000000000015')),
  'pending,pending', 'both items are 受付中 again');
SELECT is(
  (SELECT pg_catalog.jsonb_agg(pg_catalog.to_jsonb(l) ORDER BY l.id) FROM public.subsidy_item_links AS l
   WHERE l.subsidy_item_id IN ('c6500000-0000-4000-8000-000000000014', 'c6500000-0000-4000-8000-000000000015')),
  (SELECT links FROM pr6_o6_before), 'the send-back leaves the purchase links byte-identical');
SELECT is(
  (SELECT pg_catalog.jsonb_agg(pg_catalog.to_jsonb(t) ORDER BY t.id) FROM public.transactions AS t
   WHERE t.id IN ('c6600000-0000-4000-8000-000000000096', 'c6600000-0000-4000-8000-000000000097')),
  (SELECT txs FROM pr6_o6_before), 'the send-back leaves the linked purchases byte-identical');
-- Grant history keeps the consult (N2 rule): purchase link plus a rejected
-- (historical) grant link. No grant is pending, so only O6 can be the cause.
SELECT is((pg_temp.st('c6500000-0000-4000-8000-000000000016', 'pending', '戻す', true) ->> 'class'),
  'consult', 'A to P with grant history stays consult');
SELECT is((pg_temp.st('c6500000-0000-4000-8000-000000000016', 'pending', '戻す', true) ->> 'can_execute'),
  'false', 'A to P with grant history is not executable');
SELECT is((pg_temp.st('c6500000-0000-4000-8000-000000000016', 'pending', '戻す', true) -> 'blockers'),
  '[{"code":"subsidy_transition_consult_required","field":null}]'::jsonb,
  'A to P with grant history is blocked by the O6 consult, not by a pending grant');
RESET ROLE;
SELECT is((private.subsidy_grant_aggregates('c6500000-0000-4000-8000-000000000016') ->> 'pending_grant_count'),
  '0', 'the grant history of item 16 holds no pending grant');
SELECT is((private.subsidy_grant_aggregates('c6500000-0000-4000-8000-000000000016') ->> 'historical_grant_link_count'),
  '1', 'item 16 carries one historical grant link');

-- Permissions and the fiscal-year rule apply to linked items as in PR2.
UPDATE public.subsidy_items SET fiscal_year_id = 2093 WHERE id = 'c6500000-0000-4000-8000-000000000008';
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000002');
SELECT throws_ok(
  $$SELECT pg_temp.st('c6500000-0000-4000-8000-000000000008', 'receipt_received', NULL, true)$$,
  '42501', 'subsidy_past_year_denied', '会計 cannot change a past-year linked item');
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000003');
SELECT is(pg_temp.verdict(pg_temp.st('c6500000-0000-4000-8000-000000000008', 'receipt_received', NULL, true)),
  'allow/false/subsidy_reason_required', 'admin past-year linked change requires a reason');
SELECT is((pg_temp.st('c6500000-0000-4000-8000-000000000008', 'receipt_received', '前年度の訂正', false) ->> 'applied'),
  'true', 'admin past-year linked change executes with a reason');
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000001');
SELECT throws_ok(
  $$SELECT pg_temp.st('c6500000-0000-4000-8000-000000000006', 'receipt_received', NULL, true)$$,
  '42501', 'subsidy_status_permission_denied', 'the applicant cannot change a linked status');
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000006');
SELECT throws_ok(
  $$SELECT pg_temp.st('c6500000-0000-4000-8000-000000000006', 'receipt_received', NULL, true)$$,
  '42501', 'subsidy_status_permission_denied', 'a group member cannot change a linked status');
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000004');
SELECT throws_ok(
  $$SELECT public.set_subsidy_status('c6500000-0000-4000-8000-000000000006', 'approved', 1,
      'receipt_received', NULL, NULL, true)$$,
  '42501', 'subsidy_status_permission_denied', 'Tier 7 is denied despite the accounting role');
SELECT pg_temp.act('c6000000-0000-4000-8000-000000000005', '{"app_metadata":{"must_change_password":true}}');
SELECT throws_ok(
  $$SELECT public.set_subsidy_status('c6500000-0000-4000-8000-000000000006', 'approved', 1,
      'receipt_received', NULL, NULL, true)$$,
  '42501', 'subsidy_password_change_required', 'a password-pending actor is denied');
RESET ROLE;
SET LOCAL ROLE anon;
SELECT throws_ok(
  $$SELECT public.set_subsidy_status('c6500000-0000-4000-8000-000000000006', 'approved', 1,
      'receipt_received', NULL, NULL, true)$$,
  '42501', 'permission denied for function set_subsidy_status', 'anon cannot execute the RPC');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
