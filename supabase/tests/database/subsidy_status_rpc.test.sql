-- pgTAP: atomic subsidy status RPC contract and legacy transition policy.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT no_plan();

INSERT INTO auth.users (id, email) VALUES
  ('b2000000-0000-4000-8000-000000000001', 'pr2-applicant@example.test'),
  ('b2000000-0000-4000-8000-000000000002', 'pr2-accounting@example.test'),
  ('b2000000-0000-4000-8000-000000000003', 'pr2-admin@example.test'),
  ('b2000000-0000-4000-8000-000000000004', 'pr2-group-manager@example.test'),
  ('b2000000-0000-4000-8000-000000000005', 'pr2-tier7@example.test'),
  ('b2000000-0000-4000-8000-000000000006', 'pr2-pending-password@example.test'),
  ('b2000000-0000-4000-8000-000000000007', 'pr2-no-profile@example.test'),
  ('b2000000-0000-4000-8000-000000000008', 'pr2-bucho@example.test'),
  ('b2000000-0000-4000-8000-000000000009', 'pr2-fukubucho@example.test');

INSERT INTO public.profiles (id, name, student_number, grade) VALUES
  ('b2000000-0000-4000-8000-000000000001', 'PR2 applicant', '992001', 1),
  ('b2000000-0000-4000-8000-000000000002', 'PR2 accounting', '992002', 2),
  ('b2000000-0000-4000-8000-000000000003', 'PR2 admin', '992003', 3),
  ('b2000000-0000-4000-8000-000000000004', 'PR2 group manager', '992004', 4),
  ('b2000000-0000-4000-8000-000000000005', 'PR2 tier 7', '992005', 7),
  ('b2000000-0000-4000-8000-000000000006', 'PR2 pending password', '992006', 2),
  ('b2000000-0000-4000-8000-000000000008', 'PR2 bucho', '992008', 2),
  ('b2000000-0000-4000-8000-000000000009', 'PR2 fukubucho', '992009', 2);

UPDATE public.fiscal_years SET is_current = false WHERE is_current;
INSERT INTO public.fiscal_years (year, start_date, end_date, is_current) VALUES
  (2098, '2098-04-01', '2099-03-31', false),
  (2099, '2099-04-01', '2100-03-31', true);
-- accounting_groups_single_club allows one club row: park the seeded club group
-- so this fixture owns the slot (rolled back with the rest of the test).
UPDATE public.accounting_groups SET type = 'general' WHERE type = 'club';
INSERT INTO public.accounting_groups (id, name, type) VALUES
  ('b2300000-0000-4000-8000-000000000001', 'PR2 general group', 'general'),
  ('b2300000-0000-4000-8000-000000000002', 'PR2 club group', 'club');
INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('b2100000-0000-4000-8000-000000000001', '会計', 'accounting', NULL),
  ('b2100000-0000-4000-8000-000000000002', 'PR2 admin', 'admin', NULL),
  ('b2100000-0000-4000-8000-000000000003', 'PR2 group manager', 'general', 'b2300000-0000-4000-8000-000000000001'),
  ('b2100000-0000-4000-8000-000000000004', '仮部員', 'accounting', NULL),
  ('b2100000-0000-4000-8000-000000000005', '部長', 'leader', NULL),
  ('b2100000-0000-4000-8000-000000000006', '副部長', 'leader', NULL);
INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('b2000000-0000-4000-8000-000000000002', 'b2100000-0000-4000-8000-000000000001'),
  ('b2000000-0000-4000-8000-000000000003', 'b2100000-0000-4000-8000-000000000002'),
  ('b2000000-0000-4000-8000-000000000004', 'b2100000-0000-4000-8000-000000000003'),
  ('b2000000-0000-4000-8000-000000000005', 'b2100000-0000-4000-8000-000000000001'),
  ('b2000000-0000-4000-8000-000000000005', 'b2100000-0000-4000-8000-000000000004'),
  ('b2000000-0000-4000-8000-000000000006', 'b2100000-0000-4000-8000-000000000001'),
  ('b2000000-0000-4000-8000-000000000008', 'b2100000-0000-4000-8000-000000000005'),
  ('b2000000-0000-4000-8000-000000000009', 'b2100000-0000-4000-8000-000000000006');

INSERT INTO public.subsidy_items (
  id, category, term, expense_type, accounting_group_id, applicant_id,
  fiscal_year_id, name, requested_amount, approved_amount, actual_amount,
  receipt_date, receipt_url, justification, status
) VALUES
  ('b2500000-0000-4000-8000-000000000001', 'activity', 1, 'equipment', 'b2300000-0000-4000-8000-000000000001', 'b2000000-0000-4000-8000-000000000001', 2099, 'Legacy pending', 10000, NULL, 0, NULL, NULL, 'reason', 'pending'),
  ('b2500000-0000-4000-8000-000000000002', 'activity', 1, 'equipment', 'b2300000-0000-4000-8000-000000000001', 'b2000000-0000-4000-8000-000000000001', 2099, 'Approved with evidence', 10000, 8000, 6000, '2099-05-10', 'receipt.png', 'reason', 'approved'),
  ('b2500000-0000-4000-8000-000000000003', 'activity', 1, 'equipment', 'b2300000-0000-4000-8000-000000000001', 'b2000000-0000-4000-8000-000000000001', 2099, 'Past item', 10000, 8000, 6000, NULL, 'receipt.png', 'reason', 'pending'),
  ('b2500000-0000-4000-8000-000000000004', 'activity', 1, 'equipment', 'b2300000-0000-4000-8000-000000000001', 'b2000000-0000-4000-8000-000000000001', 2099, 'Linked item', 10000, 8000, 6000, NULL, 'receipt.png', 'reason', 'pending'),
  ('b2500000-0000-4000-8000-000000000005', 'activity', 1, 'equipment', 'b2300000-0000-4000-8000-000000000001', 'b2000000-0000-4000-8000-000000000001', 2099, 'Warn item', 10000, 8000, 6000, NULL, 'receipt.png', 'reason', 'approved'),
  ('b2500000-0000-4000-8000-000000000006', 'activity', 1, 'equipment', 'b2300000-0000-4000-8000-000000000001', 'b2000000-0000-4000-8000-000000000002', 2099, 'Accounting own item', 10000, NULL, 0, NULL, NULL, 'reason', 'pending'),
  ('b2500000-0000-4000-8000-000000000007', 'activity', 1, 'equipment', 'b2300000-0000-4000-8000-000000000001', 'b2000000-0000-4000-8000-000000000001', 2099, 'Deleted item', 10000, NULL, 0, NULL, NULL, 'reason', 'pending');
UPDATE public.subsidy_items SET fiscal_year_id = 2098
WHERE id = 'b2500000-0000-4000-8000-000000000003';
UPDATE public.subsidy_items SET ledger_mode = 'linked'
WHERE id = 'b2500000-0000-4000-8000-000000000004';
UPDATE public.subsidy_items SET deleted_at = pg_catalog.now()
WHERE id = 'b2500000-0000-4000-8000-000000000007';

INSERT INTO public.financial_accounts (id, name, type)
VALUES ('b2700000-0000-4000-8000-000000000001', 'PR2 cash', 'cash');
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, transaction_kind, approval_status, created_by
) VALUES (
  'b2600000-0000-4000-8000-000000000001', '2099-05-01', -500,
  'PR2 unchanged transaction', 'b2300000-0000-4000-8000-000000000001', 2099,
  'b2700000-0000-4000-8000-000000000001', 'expense', 'pending', 'b2000000-0000-4000-8000-000000000002'
);
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, transaction_kind, approval_status, created_by, subsidy_item_id
) VALUES (
  'b2600000-0000-4000-8000-000000000002', '2099-05-11', -700,
  'PR2 unexecuted linked legacy transaction', 'b2300000-0000-4000-8000-000000000001', 2099,
  'b2700000-0000-4000-8000-000000000001', 'expense', 'approved', 'b2000000-0000-4000-8000-000000000002',
  'b2500000-0000-4000-8000-000000000002'
);
CREATE TEMP TABLE pr2_transaction_snapshot AS
SELECT pg_catalog.to_jsonb(transaction_row) AS row_data
FROM public.transactions AS transaction_row
WHERE transaction_row.id = 'b2600000-0000-4000-8000-000000000001';
GRANT SELECT ON pr2_transaction_snapshot TO authenticated;
CREATE TEMP TABLE pr2_unexecuted_item_snapshot AS
SELECT requested_amount, approved_amount, actual_amount, receipt_date, receipt_url
FROM public.subsidy_items
WHERE id = 'b2500000-0000-4000-8000-000000000002';
CREATE TEMP TABLE pr2_unexecuted_transaction_snapshot AS
SELECT pg_catalog.to_jsonb(transaction_row) AS row_data
FROM public.transactions AS transaction_row
WHERE transaction_row.id = 'b2600000-0000-4000-8000-000000000002';
GRANT SELECT ON pr2_unexecuted_item_snapshot, pr2_unexecuted_transaction_snapshot TO authenticated;

SELECT is(
  (SELECT p.proowner::regrole::text FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'public.set_subsidy_status(uuid,public.subsidy_status,integer,public.subsidy_status,text,integer,boolean,boolean)'::regprocedure),
  'postgres', 'RPC is owned by postgres'
);
SELECT ok(
  (SELECT p.prosecdef AND p.proconfig @> ARRAY['search_path=""']
   FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'public.set_subsidy_status(uuid,public.subsidy_status,integer,public.subsidy_status,text,integer,boolean,boolean)'::regprocedure),
  'RPC is SECURITY DEFINER with an empty search path'
);
SELECT ok(
  has_function_privilege('authenticated', 'public.set_subsidy_status(uuid,public.subsidy_status,integer,public.subsidy_status,text,integer,boolean,boolean)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.set_subsidy_status(uuid,public.subsidy_status,integer,public.subsidy_status,text,integer,boolean,boolean)', 'EXECUTE')
  AND NOT has_function_privilege('service_role', 'public.set_subsidy_status(uuid,public.subsidy_status,integer,public.subsidy_status,text,integer,boolean,boolean)', 'EXECUTE')
  AND NOT EXISTS (
    SELECT 1 FROM pg_catalog.aclexplode(
      (SELECT p.proacl FROM pg_catalog.pg_proc AS p
       WHERE p.oid = 'public.set_subsidy_status(uuid,public.subsidy_status,integer,public.subsidy_status,text,integer,boolean,boolean)'::regprocedure)
    ) AS acl WHERE acl.grantee = 0 AND acl.privilege_type = 'EXECUTE'
  ), 'only authenticated can execute the RPC'
);
SELECT ok(
  NOT has_function_privilege('authenticated', 'private.classify_subsidy_status(uuid,text,public.subsidy_status,public.subsidy_status,integer,boolean,text,integer,integer,integer,text,boolean,boolean)', 'EXECUTE'),
  'API roles cannot execute the private classifier'
);
SELECT ok(
  pg_catalog.pg_get_functiondef('public.set_subsidy_status(uuid,public.subsidy_status,integer,public.subsidy_status,text,integer,boolean,boolean)'::regprocedure)
    LIKE '%can_file_into_group%'
  AND pg_catalog.pg_get_functiondef('public.set_subsidy_status(uuid,public.subsidy_status,integer,public.subsidy_status,text,integer,boolean,boolean)'::regprocedure)
    NOT SIMILAR TO '%(UPDATE|INSERT INTO|DELETE FROM) public.transactions%',
  'RPC rechecks group filing permission and never writes transaction rows'
);
-- PR6a: the linked branch locks link transactions FOR SHARE (spec 4.2), so the
-- former "does not read transaction rows" assertion is replaced by the write
-- check above plus this lock-mode check.
SELECT ok(
  pg_catalog.pg_get_functiondef('public.set_subsidy_status(uuid,public.subsidy_status,integer,public.subsidy_status,text,integer,boolean,boolean)'::regprocedure)
    LIKE '%FROM public.transactions AS t%FOR SHARE%'
  AND pg_catalog.pg_get_functiondef('public.set_subsidy_status(uuid,public.subsidy_status,integer,public.subsidy_status,text,integer,boolean,boolean)'::regprocedure)
    NOT LIKE '%FOR UPDATE OF t%',
  'RPC reads transaction rows only to take FOR SHARE locks for linked items'
);

WITH statuses(status) AS (
  SELECT unnest(ARRAY[
    'pending', 'accounting_received', 'application_in_progress', 'rejected',
    'application_rejected', 'approved', 'receipt_received', 'receipt_submitted',
    'unexecuted', 'paid'
  ]::public.subsidy_status[])
), actual AS (
  SELECT source.status AS from_status, target.status AS to_status,
    private.classify_subsidy_status(
      'b2500000-0000-4000-8000-000000000001', 'legacy_virtual',
      source.status, target.status, 1, false, 'receipt.png', 100, 100,
      NULL, 'test reason', false, false
    ) ->> 'class' AS actual_class
  FROM statuses AS source CROSS JOIN statuses AS target
), expected AS (
  SELECT source.status AS from_status, target.status AS to_status,
    CASE
      WHEN source.status = target.status THEN 'allow'
      WHEN target.status = 'rejected' AND source.status <> 'accounting_received' THEN 'forbidden'
      WHEN source.status = 'paid' OR target.status = 'paid' THEN
        CASE WHEN source.status = 'receipt_submitted' AND target.status = 'paid' THEN 'allow' ELSE 'consult' END
      WHEN (source.status, target.status) IN (
        ('pending'::public.subsidy_status, 'accounting_received'::public.subsidy_status),
        ('accounting_received'::public.subsidy_status, 'application_in_progress'::public.subsidy_status),
        ('accounting_received'::public.subsidy_status, 'rejected'::public.subsidy_status),
        ('application_in_progress'::public.subsidy_status, 'application_rejected'::public.subsidy_status),
        ('application_in_progress'::public.subsidy_status, 'approved'::public.subsidy_status),
        ('approved'::public.subsidy_status, 'receipt_received'::public.subsidy_status),
        ('approved'::public.subsidy_status, 'unexecuted'::public.subsidy_status),
        ('receipt_received'::public.subsidy_status, 'receipt_submitted'::public.subsidy_status),
        ('receipt_received'::public.subsidy_status, 'unexecuted'::public.subsidy_status)
      ) THEN 'allow'
      ELSE 'warn'
    END AS expected_class
  FROM statuses AS source CROSS JOIN statuses AS target
)
SELECT is(
  (SELECT count(*) FROM actual JOIN expected USING (from_status, to_status)
   WHERE actual_class <> expected_class),
  0::bigint,
  'all 100 legacy transition pairs match the binding matrix'
);

SELECT is(
  private.classify_subsidy_status(
    'b2500000-0000-4000-8000-000000000001', 'legacy_virtual',
    'receipt_submitted', 'paid', 1, false, 'receipt.png', 100, 100,
    NULL, 'payment confirmed', false, false
  ) ->> 'class',
  'allow', 'S to D is allowed with the approved confirmation path'
);
SELECT is(
  private.classify_subsidy_status(
    'b2500000-0000-4000-8000-000000000001', 'legacy_virtual',
    'approved', 'receipt_received', 1, false, NULL, 0, 100,
    NULL, NULL, false, false
  ) ->> 'can_execute',
  'false', 'V to C stays allow-class but missing evidence blocks execution'
);
SELECT is(
  private.classify_subsidy_status(
    'b2500000-0000-4000-8000-000000000001', 'legacy_virtual',
    'pending', 'receipt_submitted', 1, false, NULL, 0, 100,
    NULL, NULL, false, false
  ) ->> 'class',
  'consult', 'skipping receipt stages with missing evidence is consult'
);
SELECT ok(
  (private.classify_subsidy_status(
    'b2500000-0000-4000-8000-000000000001', 'legacy_virtual',
    'pending', 'receipt_submitted', 1, false, NULL, 0, 100,
    NULL, NULL, false, false
  ) -> 'blockers') @> '[
    {"code":"subsidy_transition_consult_required","field":null},
    {"code":"subsidy_receipt_required","field":"receipt_url"},
    {"code":"subsidy_actual_amount_required","field":"actual_amount"}
  ]'::jsonb,
  'skipped receipt stage reports consult and both missing evidence blockers'
);
SELECT is(
  private.classify_subsidy_status(
    'b2500000-0000-4000-8000-000000000001', 'legacy_virtual',
    'receipt_received', 'receipt_submitted', 1, false, 'receipt.png', 0, 100,
    NULL, NULL, false, false
  ) ->> 'can_execute',
  'false', 'ordinary receipt progression requires a positive actual amount'
);
SELECT is(
  (private.classify_subsidy_status(
    'b2500000-0000-4000-8000-000000000001', 'legacy_virtual',
    'application_in_progress', 'approved', 1, false, NULL, 0, NULL,
    NULL, NULL, false, false
  ) -> 'blockers' -> 0 ->> 'code'),
  'subsidy_approved_amount_required', 'entry into approved requires an effective amount'
);
SELECT is(
  (private.classify_subsidy_status(
    'b2500000-0000-4000-8000-000000000001', 'legacy_virtual',
    'accounting_received', 'rejected', 1, false, NULL, 0, NULL,
    NULL, NULL, false, false
  ) -> 'blockers' -> 0 ->> 'code'),
  'subsidy_reason_required', 'accounting rejection requires a reason'
);
SELECT is(
  (private.classify_subsidy_status(
    'b2500000-0000-4000-8000-000000000001', 'legacy_virtual',
    'application_in_progress', 'application_rejected', 1, false, NULL, 0, NULL,
    NULL, NULL, false, false
  ) -> 'reason_required'),
  'true', 'application rejection requires a reason'
);
SELECT ok(
  private.classify_subsidy_status(
    'b2500000-0000-4000-8000-000000000001', 'legacy_virtual',
    'receipt_submitted', 'paid', 1, false, 'receipt.png', 100, 100,
    NULL, 'confirmed', false, false
  ) -> 'warnings' @> '["transactions_preserved","legacy_ledger_recalculated"]'::jsonb,
  'S to D reports legacy ledger effects and transaction preservation'
);

WITH statuses(status) AS (
  SELECT unnest(ARRAY[
    'pending', 'accounting_received', 'application_in_progress', 'rejected',
    'application_rejected', 'approved', 'receipt_received', 'receipt_submitted',
    'unexecuted', 'paid'
  ]::public.subsidy_status[])
), actual AS (
  SELECT source.status AS from_status, target.status AS to_status,
    private.classify_subsidy_status(
      'b2500000-0000-4000-8000-000000000004', 'linked',
      source.status, target.status, 2, false, 'receipt.png', 100, 100,
      NULL, 'test reason', false, false
    ) ->> 'class' AS actual_class
  FROM statuses AS source CROSS JOIN statuses AS target
), expected AS (
  SELECT source.status AS from_status, target.status AS to_status,
    CASE
      WHEN source.status = target.status THEN 'allow'
      WHEN target.status = 'rejected' AND source.status <> 'accounting_received' THEN 'forbidden'
      ELSE 'consult'
    END AS expected_class
  FROM statuses AS source CROSS JOIN statuses AS target
)
SELECT is(
  (SELECT count(*) FROM actual JOIN expected USING (from_status, to_status)
   WHERE actual_class <> expected_class),
  0::bigint, 'linked items allow only no-op, keep invalid rejection forbidden and consult otherwise'
);

-- Keep this test valid at both rollout boundaries: old direct writes work at
-- PR2a, then PR2c closes them while RPC writes keep the same fixture state.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"b2000000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT CASE WHEN EXISTS (
  SELECT 1 FROM pg_catalog.pg_trigger
  WHERE tgrelid = 'public.subsidy_items'::regclass
    AND tgname = 'a_guard_subsidy_items_status_write'
) THEN
  throws_ok(
    $$UPDATE public.subsidy_items SET status = 'accounting_received'
      WHERE id = 'b2500000-0000-4000-8000-000000000001'$$,
    '42501', 'subsidy_status_rpc_required',
    'PR2c direct API status update is denied'
  )
ELSE
  lives_ok(
    $$UPDATE public.subsidy_items SET status = 'accounting_received'
      WHERE id = 'b2500000-0000-4000-8000-000000000001'$$,
    'old app direct status UPDATE still works after PR2a'
  )
END;
RESET ROLE;
UPDATE public.subsidy_items SET status = 'accounting_received'
WHERE id = 'b2500000-0000-4000-8000-000000000001'
  AND status = 'pending';
SET LOCAL ROLE authenticated;
SELECT is(
  (SELECT status::text FROM public.subsidy_items WHERE id = 'b2500000-0000-4000-8000-000000000001'),
  'accounting_received', 'fixture is at the same status in the PR2a and PR2c schemas'
);
SELECT is(
  (SELECT version FROM public.subsidy_items WHERE id = 'b2500000-0000-4000-8000-000000000001'),
  2, 'legacy direct status update receives one version increment'
);

SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000001', 'pending', 2,
      'application_in_progress', NULL, NULL, true
    )$$,
  '55000', 'subsidy_status_conflict', 'expected status mismatch conflicts'
);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000001', 'accounting_received', 1,
      'application_in_progress', NULL, NULL, true
    )$$,
  '55000', 'subsidy_status_conflict', 'expected version mismatch conflicts'
);

SELECT is(
  (public.set_subsidy_status(
    'b2500000-0000-4000-8000-000000000001', 'accounting_received', 2,
    'application_in_progress', NULL, NULL, true
  ) ->> 'can_execute'),
  'true', 'current expected status/version produces an executable dry-run'
);
SELECT is(
  (SELECT version FROM public.subsidy_items WHERE id = 'b2500000-0000-4000-8000-000000000001'),
  2, 'dry-run does not increment version'
);
SELECT is(
  (SELECT count(*) FROM public.audit_logs WHERE record_id = 'b2500000-0000-4000-8000-000000000001'),
  2::bigint, 'dry-run writes no audit rows beyond fixture insert and prior legacy update'
);

SELECT is(
  (public.set_subsidy_status(
    'b2500000-0000-4000-8000-000000000001', 'accounting_received', 2,
    'application_in_progress', NULL, NULL, false
  ) ->> 'applied'),
  'true', 'RPC applies an allowed transition'
);
SELECT is(
  (SELECT status::text FROM public.subsidy_items WHERE id = 'b2500000-0000-4000-8000-000000000001'),
  'application_in_progress', 'RPC persists requested status'
);
SELECT is(
  (SELECT pg_catalog.to_jsonb(transaction_row)
   FROM public.transactions AS transaction_row
   WHERE transaction_row.id = 'b2600000-0000-4000-8000-000000000001'),
  (SELECT row_data FROM pr2_transaction_snapshot),
  'status change leaves transaction row byte-for-byte unchanged'
);
SELECT is(
  (SELECT version FROM public.subsidy_items WHERE id = 'b2500000-0000-4000-8000-000000000001'),
  3, 'RPC mutation increments version exactly once'
);
SELECT is(
  (SELECT count(*) FROM public.audit_logs
   WHERE record_id = 'b2500000-0000-4000-8000-000000000001' AND action = 'UPDATE'),
  3::bigint, 'RPC mutation writes one trigger audit and one RPC audit'
);
SELECT ok(
  EXISTS (
    SELECT 1 FROM public.audit_logs
    WHERE record_id = 'b2500000-0000-4000-8000-000000000001'
      AND source = 'db_rpc' AND actor_kind = 'user'
      AND changed_by = 'b2000000-0000-4000-8000-000000000002'
      AND operation_id IS NOT NULL
      AND new_data -> '_rpc' ->> 'name' = 'set_subsidy_status'
      AND new_data -> '_rpc' ->> 'transition_class' = 'allow'
  ), 'RPC audit records the actor, reason metadata, class and operation id'
);
SELECT ok(
  EXISTS (
    SELECT 1 FROM public.audit_logs
    WHERE record_id = 'b2500000-0000-4000-8000-000000000001'
      AND source = 'db_trigger' AND action = 'UPDATE'
      AND old_data ->> 'version' = '2' AND new_data ->> 'version' = '3'
  ), 'existing row audit snapshots include both versions'
);
CREATE TEMP TABLE pr2_noop_snapshot AS
SELECT version, updated_at FROM public.subsidy_items
WHERE id = 'b2500000-0000-4000-8000-000000000001';
GRANT SELECT ON pr2_noop_snapshot TO authenticated;
SELECT is(
  (public.set_subsidy_status(
    'b2500000-0000-4000-8000-000000000001', 'application_in_progress', 3,
    'application_in_progress', NULL, NULL, false
  ) ->> 'idempotent'),
  'true', 'same-status request is idempotent'
);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000001', 'application_in_progress', 2,
      'application_in_progress', NULL, NULL, false
    )$$,
  '55000', 'subsidy_status_conflict', 'stale same-target retry conflicts'
);
SELECT is(
  (SELECT count(*) FROM public.audit_logs
   WHERE record_id = 'b2500000-0000-4000-8000-000000000001' AND action = 'UPDATE'),
  3::bigint, 'same-state no-op adds no audit row'
);
SELECT is(
  (SELECT version FROM public.subsidy_items WHERE id = 'b2500000-0000-4000-8000-000000000001'),
  (SELECT version FROM pr2_noop_snapshot),
  'same-state no-op keeps version unchanged'
);
SELECT is(
  (SELECT updated_at FROM public.subsidy_items WHERE id = 'b2500000-0000-4000-8000-000000000001'),
  (SELECT updated_at FROM pr2_noop_snapshot),
  'same-state no-op keeps updated_at unchanged'
);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000002', 'approved', 1,
      'approved', NULL, 1, false
    )$$,
  '22023', 'subsidy_invalid_input', 'same-status approved amount cannot be changed through RPC'
);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000001', 'application_in_progress', 0,
      'application_in_progress', NULL, NULL, false
    )$$,
  '22023', 'subsidy_invalid_input', 'expected version must be positive'
);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000001', 'application_in_progress', 3,
      'application_in_progress', NULL, NULL, NULL
    )$$,
  '22023', 'subsidy_invalid_input', 'explicit null dry-run is invalid'
);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000006', 'pending', 1,
      'approved', NULL, -1, false
    )$$,
  '22023', 'subsidy_invalid_input', 'approved amount cannot be negative'
);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000006', 'pending', 1,
      'application_in_progress', NULL, 0, false
    )$$,
  '22023', 'subsidy_invalid_input', 'approved amount cannot be supplied for another target'
);

-- An accounting user may manage their own subsidy item; status RPC is not
-- transaction reimbursement approval and has no self-approval prohibition.
SELECT is(
  (public.set_subsidy_status(
    'b2500000-0000-4000-8000-000000000006', 'pending', 1,
    'application_in_progress', 'accounting self status transition', NULL, false
  ) ->> 'applied'),
  'true', 'accounting user may use the RPC for their own item'
);
SELECT is(
  (public.set_subsidy_status(
    'b2500000-0000-4000-8000-000000000006', 'application_in_progress', 2,
    'approved', NULL, 0, false
  ) ->> 'applied'),
  'true', 'accounting user may approve their own subsidy item'
);
SELECT is(
  (SELECT approved_amount FROM public.subsidy_items WHERE id = 'b2500000-0000-4000-8000-000000000006'),
  0, 'zero is a distinct valid approved amount'
);
SELECT is(
  (SELECT status::text FROM public.subsidy_items WHERE id = 'b2500000-0000-4000-8000-000000000006'),
  'approved', 'accounting own-item status is approved after RPC'
);
SELECT is(
  (SELECT version FROM public.subsidy_items WHERE id = 'b2500000-0000-4000-8000-000000000006'),
  3, 'accounting own-item RPC increments version once'
);

SELECT is(
  (public.set_subsidy_status(
    'b2500000-0000-4000-8000-000000000005', 'approved', 1,
    'pending', NULL, NULL, true
  ) -> 'blockers' -> 0 ->> 'code'),
  'subsidy_reason_required', 'backward warn transition requires a reason'
);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000005', 'approved', 1,
      'pending', '   ', NULL, false
    )$$,
  '22023', 'subsidy_reason_required', 'whitespace reason is treated as blank'
);
SELECT is(
  (public.set_subsidy_status(
    'b2500000-0000-4000-8000-000000000005', 'approved', 1,
    'unexecuted', 'unspent funds', NULL, true
  ) ->> 'reason_required'),
  'true', 'entering unexecuted requires a reason even for allow-class transition'
);
SELECT is(
  (public.set_subsidy_status(
    'b2500000-0000-4000-8000-000000000005', 'approved', 1,
    'unexecuted', NULL, NULL, true
  ) -> 'blockers' -> 0 ->> 'code'),
  'subsidy_reason_required', 'unexecuted dry-run reports its missing reason'
);

SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000002', 'approved', 1,
      'paid', NULL, NULL, false
    )$$,
  '42501', 'subsidy_transition_consult_required', 'paid exits and unapproved payment entries consult'
);
SELECT is(
  (public.set_subsidy_status(
    'b2500000-0000-4000-8000-000000000002', 'approved',
    (SELECT version FROM public.subsidy_items WHERE id = 'b2500000-0000-4000-8000-000000000002'),
    'unexecuted', '未使用分を確定', NULL, false
  ) ->> 'applied'),
  'true', 'RPC executes approved to unexecuted for a legacy item with a linked legacy transaction'
);
SELECT is(
  (SELECT status::text FROM public.subsidy_items WHERE id = 'b2500000-0000-4000-8000-000000000002'),
  'unexecuted', 'legacy item status changes to unexecuted'
);
SELECT is(
  (SELECT pg_catalog.to_jsonb(transaction_row)
   FROM public.transactions AS transaction_row
   WHERE transaction_row.id = 'b2600000-0000-4000-8000-000000000002'),
  (SELECT row_data FROM pr2_unexecuted_transaction_snapshot),
  'unexecuted transition leaves the linked legacy transaction unchanged'
);
SELECT is(
  (SELECT requested_amount FROM public.subsidy_items WHERE id = 'b2500000-0000-4000-8000-000000000002'),
  (SELECT requested_amount FROM pr2_unexecuted_item_snapshot),
  'unexecuted transition preserves requested amount'
);
SELECT is(
  (SELECT approved_amount FROM public.subsidy_items WHERE id = 'b2500000-0000-4000-8000-000000000002'),
  (SELECT approved_amount FROM pr2_unexecuted_item_snapshot),
  'unexecuted transition preserves approved amount'
);
SELECT is(
  (SELECT actual_amount FROM public.subsidy_items WHERE id = 'b2500000-0000-4000-8000-000000000002'),
  (SELECT actual_amount FROM pr2_unexecuted_item_snapshot),
  'unexecuted transition preserves actual amount'
);
SELECT is(
  (SELECT receipt_date FROM public.subsidy_items WHERE id = 'b2500000-0000-4000-8000-000000000002'),
  (SELECT receipt_date FROM pr2_unexecuted_item_snapshot),
  'unexecuted transition preserves receipt date'
);
SELECT is(
  (SELECT receipt_url FROM public.subsidy_items WHERE id = 'b2500000-0000-4000-8000-000000000002'),
  (SELECT receipt_url FROM pr2_unexecuted_item_snapshot),
  'unexecuted transition preserves receipt URL'
);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000001', 'application_in_progress', 3,
      'rejected', 'invalid', NULL, false
    )$$,
  '42501', 'subsidy_rejected_from_invalid', 'invalid rejection remains forbidden'
);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000003', 'pending', 2,
      'accounting_received', NULL, NULL, false
    )$$,
  '42501', 'subsidy_past_year_denied', 'accounting cannot mutate a past fiscal year'
);
-- PR6a replaced the PR2 "linked transitions are blocked" assertions (spec
-- 9.1): linked items now follow the linked matrix. Entries into or out of
-- paid requires the explicit grant operation (PR7 7a).
SELECT is(
  (public.set_subsidy_status(
    'b2500000-0000-4000-8000-000000000004', 'pending', 2,
    'paid', 'payment', NULL, true
  ) -> 'blockers' -> 0 ->> 'code'),
  'subsidy_grant_rpc_required', 'linked entry into paid requires an explicit grant RPC even in dry-run'
);
SELECT is(
  (public.set_subsidy_status(
    'b2500000-0000-4000-8000-000000000004', 'pending', 2,
    'application_in_progress', NULL, NULL, true
  ) - 'id'),
  '{"schema_version":1,"ledger_mode":"linked","from":"pending","to":"application_in_progress","version":2,"result_version":2,"class":"warn","can_execute":false,"dry_run":true,"applied":false,"idempotent":false,"reason_required":true,"effective_approved_amount":8000,"effects":{"transactions":"unchanged","amount_fields":"preserved","receipt_fields":"preserved","filing_locked_before":false,"filing_locked_after":false,"legacy_ledger_may_change":false,"filing_snapshot":"none"},"warnings":["reopen_item"],"blockers":[{"code":"subsidy_reason_required","field":"reason"}],"linked":{"purchase_link_count":0,"confirmed_count":0,"confirmed_total":0,"pending_count":0,"invalid_count":0,"rejected_count":0,"requested_amount":10000,"approved_amount":8000,"partial_purchase":true,"partial_acknowledgement_required":false,"grant_link_count":0,"received_total":0,"confirmed_grant_count":0,"pending_grant_count":0,"pending_grant_total":0,"correction_in_progress":false,"historical_grant_link_count":0,"filing_count":0,"next_filing_no":1}}'::jsonb,
  'linked P to I is now a warn-class transition whose dry-run only lacks a reason'
);
SELECT is(
  (SELECT status::text FROM public.subsidy_items WHERE id = 'b2500000-0000-4000-8000-000000000004'),
  'pending', 'linked restriction does not write the item'
);
SELECT is(
  (public.set_subsidy_status(
    'b2500000-0000-4000-8000-000000000004', 'pending', 2,
    'pending', NULL, NULL, false
  ) ->> 'idempotent'),
  'true', 'linked exact-version same-status request is a no-op'
);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000004', 'pending', 2,
      'paid', 'payment', NULL, false
    )$$,
  '42501', 'subsidy_grant_rpc_required', 'linked execution into paid remains blocked'
);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000004', 'pending', 2,
      'application_in_progress', NULL, NULL, false
    )$$,
  '22023', 'subsidy_reason_required', 'linked warn execution without a reason raises its first blocker'
);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'ffffffff-ffff-4fff-8fff-ffffffffffff', 'pending', 1,
      'accounting_received', NULL, NULL, true
    )$$,
  'P0002', 'subsidy_item_not_found', 'missing item uses the mapped not-found error'
);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000007', 'pending', 2,
      'accounting_received', NULL, NULL, true
    )$$,
  'P0002', 'subsidy_item_not_found', 'soft-deleted item has the same not-found error'
);

RESET ROLE;

-- The RPC ignores the linked-ledger feature flag. Exercise its accidental-true
-- state locally, then restore the seeded false value before the test rolls back.
UPDATE public.system_config SET value = 'true'
WHERE key = 'subsidy_linked_ledger_enabled';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"b2000000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000004', 'pending', 2,
      'paid', 'payment', NULL, false
    )$$,
  '42501', 'subsidy_grant_rpc_required', 'linked entry into paid stays blocked if flag is accidentally true'
);
SELECT is(
  (public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000004', 'pending', 2,
      'accounting_received', NULL, NULL, false
    ) ->> 'applied'),
  'true', 'linked allow-class transitions run regardless of the flag'
);
SELECT is(
  (SELECT status::text || '/' || version::text FROM public.subsidy_items
   WHERE id = 'b2500000-0000-4000-8000-000000000004'),
  'accounting_received/3', 'linked transition persisted with one version bump'
);
RESET ROLE;
UPDATE public.system_config SET value = 'false'
WHERE key = 'subsidy_linked_ledger_enabled';
SELECT is(
  (SELECT value FROM public.system_config WHERE key = 'subsidy_linked_ledger_enabled'),
  'false', 'linked-ledger feature flag is false after the local check'
);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"b2000000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000001', 'application_in_progress', 3,
      'approved', NULL, NULL, true
    )$$,
  '42501', 'subsidy_status_permission_denied', 'applicant cannot change own status'
);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000001', 'application_in_progress', 3,
      'application_in_progress', NULL, NULL, true
    )$$,
  '42501', 'subsidy_status_permission_denied', 'applicant cannot request even a same-status no-op'
);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'ffffffff-ffff-4fff-8fff-ffffffffffff', 'pending', 1,
      'application_in_progress', NULL, NULL, true
    )$$,
  '42501', 'subsidy_status_permission_denied', 'unauthorized actor cannot learn whether item exists'
);
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"b2000000-0000-4000-8000-000000000004","role":"authenticated"}', true);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000001', 'application_in_progress', 3,
      'approved', NULL, NULL, true
    )$$,
  '42501', 'subsidy_status_permission_denied', 'ordinary group manager cannot change status'
);
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"b2000000-0000-4000-8000-000000000008","role":"authenticated"}', true);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000001', 'application_in_progress', 3,
      'approved', NULL, NULL, true
    )$$,
  '42501', 'subsidy_status_permission_denied', '部長 cannot change status'
);
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"b2000000-0000-4000-8000-000000000009","role":"authenticated"}', true);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000001', 'application_in_progress', 3,
      'approved', NULL, NULL, true
    )$$,
  '42501', 'subsidy_status_permission_denied', '副部長 cannot change status'
);
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"b2000000-0000-4000-8000-000000000007","role":"authenticated"}', true);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000001', 'application_in_progress', 3,
      'approved', NULL, NULL, true
    )$$,
  '42501', 'subsidy_status_permission_denied', 'user without an active profile is denied'
);
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"b2000000-0000-4000-8000-000000000005","role":"authenticated"}', true);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000001', 'application_in_progress', 3,
      'approved', NULL, NULL, true
    )$$,
  '42501', 'subsidy_status_permission_denied', 'Tier 7 remains denied despite accounting role'
);
RESET ROLE;

UPDATE public.profiles SET deleted_at = pg_catalog.now()
WHERE id = 'b2000000-0000-4000-8000-000000000002';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"b2000000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000001', 'application_in_progress', 3,
      'approved', NULL, NULL, true
    )$$,
  '42501', 'subsidy_status_permission_denied', 'deleted profile is denied'
);
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated"}', true);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000001', 'application_in_progress', 3,
      'approved', NULL, NULL, true
    )$$,
  '42501', 'subsidy_auth_required', 'null UID is denied'
);
RESET ROLE;

SET LOCAL ROLE anon;
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000001', 'application_in_progress', 3,
      'approved', NULL, NULL, true
    )$$,
  '42501', 'permission denied for function set_subsidy_status', 'anon has no RPC execute privilege'
);
RESET ROLE;

SET LOCAL ROLE service_role;
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000001', 'application_in_progress', 3,
      'approved', NULL, NULL, true
    )$$,
  '42501', 'permission denied for function set_subsidy_status', 'service_role has no RPC execute privilege'
);
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"b2000000-0000-4000-8000-000000000006","role":"authenticated","app_metadata":{"must_change_password":true}}', true);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000001', 'application_in_progress', 3,
      'approved', NULL, NULL, true
    )$$,
  '42501', 'subsidy_password_change_required', 'password-pending actor is denied'
);
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"b2000000-0000-4000-8000-000000000003","role":"authenticated"}', true);
SELECT is(
  (public.set_subsidy_status(
    'b2500000-0000-4000-8000-000000000003', 'pending', 2,
    'accounting_received', 'past year correction', NULL, true
  ) ->> 'reason_required'),
  'true', 'admin past-year preview requires a reason'
);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b2500000-0000-4000-8000-000000000003', 'pending', 2,
      'accounting_received', '   ', NULL, false
    )$$,
  '22023', 'subsidy_reason_required', 'admin past-year mutation requires nonblank reason'
);
SELECT is(
  (public.set_subsidy_status(
    'b2500000-0000-4000-8000-000000000003', 'pending', 2,
    'accounting_received', 'past year correction', NULL, false
  ) ->> 'applied'),
  'true', 'admin may mutate a past-year item with a reason'
);
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
