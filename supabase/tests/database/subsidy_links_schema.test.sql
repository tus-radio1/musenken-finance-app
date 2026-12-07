-- pgTAP: Issue #90 PR4a. Schema, privileges, audit coverage and helpers of
-- the subsidy link foundation.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT no_plan();

-- ---------------------------------------------------------------------------
-- subsidy_items columns
-- ---------------------------------------------------------------------------
SELECT col_type_is('public', 'subsidy_items', 'ledger_mode', 'text', 'ledger_mode is text');
SELECT col_not_null('public', 'subsidy_items', 'ledger_mode', 'ledger_mode is NOT NULL');
SELECT col_default_is('public', 'subsidy_items', 'ledger_mode', 'legacy_virtual', 'ledger_mode defaults to legacy_virtual');
SELECT col_type_is('public', 'subsidy_items', 'filing_locked', 'boolean', 'filing_locked is boolean');
SELECT col_not_null('public', 'subsidy_items', 'filing_locked', 'filing_locked is NOT NULL');
SELECT col_default_is('public', 'subsidy_items', 'filing_locked', 'false', 'filing_locked defaults to false');
SELECT ok(
  EXISTS (SELECT 1 FROM pg_catalog.pg_constraint
          WHERE conrelid = 'public.subsidy_items'::regclass
            AND conname = 'subsidy_items_ledger_mode_check' AND contype = 'c'),
  'ledger_mode CHECK constraint exists'
);
SELECT is(
  (SELECT count(*) FROM public.subsidy_items
   WHERE ledger_mode <> 'legacy_virtual' OR filing_locked),
  0::bigint,
  'every existing item is legacy_virtual and unlocked'
);

-- ---------------------------------------------------------------------------
-- subsidy_item_links columns and constraints
-- ---------------------------------------------------------------------------
SELECT has_table('public', 'subsidy_item_links', 'subsidy_item_links exists');
SELECT col_is_pk('public', 'subsidy_item_links', 'id', 'id is the primary key');
SELECT col_type_is('public', 'subsidy_item_links', 'id', 'uuid', 'id is uuid');
SELECT col_type_is('public', 'subsidy_item_links', 'subsidy_item_id', 'uuid', 'subsidy_item_id is uuid');
SELECT col_type_is('public', 'subsidy_item_links', 'transaction_id', 'uuid', 'transaction_id is uuid');
SELECT col_type_is('public', 'subsidy_item_links', 'role', 'text', 'role is text');
SELECT col_type_is('public', 'subsidy_item_links', 'allocated_amount', 'integer', 'allocated_amount is integer');
SELECT col_type_is('public', 'subsidy_item_links', 'actual_quantity', 'numeric(12,3)', 'actual_quantity is numeric(12,3)');
SELECT col_type_is('public', 'subsidy_item_links', 'actual_unit_price', 'integer', 'actual_unit_price is integer');
SELECT col_type_is('public', 'subsidy_item_links', 'purchase_note', 'text', 'purchase_note is text');
SELECT col_type_is('public', 'subsidy_item_links', 'created_by', 'uuid', 'created_by is uuid');
SELECT col_type_is('public', 'subsidy_item_links', 'created_at', 'timestamp with time zone', 'created_at is timestamptz');
SELECT col_type_is('public', 'subsidy_item_links', 'updated_at', 'timestamp with time zone', 'updated_at is timestamptz');
SELECT col_not_null('public', 'subsidy_item_links', 'subsidy_item_id', 'subsidy_item_id is NOT NULL');
SELECT col_not_null('public', 'subsidy_item_links', 'transaction_id', 'transaction_id is NOT NULL');
SELECT col_not_null('public', 'subsidy_item_links', 'role', 'role is NOT NULL');
SELECT col_not_null('public', 'subsidy_item_links', 'allocated_amount', 'allocated_amount is NOT NULL');
SELECT col_is_null('public', 'subsidy_item_links', 'actual_quantity', 'actual_quantity is nullable');
SELECT col_is_null('public', 'subsidy_item_links', 'actual_unit_price', 'actual_unit_price is nullable');
SELECT col_is_null('public', 'subsidy_item_links', 'purchase_note', 'purchase_note is nullable');
SELECT col_not_null('public', 'subsidy_item_links', 'created_by', 'created_by is NOT NULL');
SELECT col_not_null('public', 'subsidy_item_links', 'created_at', 'created_at is NOT NULL');
SELECT col_not_null('public', 'subsidy_item_links', 'updated_at', 'updated_at is NOT NULL');
SELECT is(
  ARRAY(SELECT conname::text FROM pg_catalog.pg_constraint
        WHERE conrelid = 'public.subsidy_item_links'::regclass AND contype = 'c'
        ORDER BY conname),
  ARRAY[
    'subsidy_item_links_actual_quantity_check',
    'subsidy_item_links_actual_unit_price_check',
    'subsidy_item_links_allocated_amount_check',
    'subsidy_item_links_grant_fields_check',
    'subsidy_item_links_purchase_note_check',
    'subsidy_item_links_role_check'
  ],
  'links CHECK constraints are named as specified'
);
SELECT ok(
  EXISTS (SELECT 1 FROM pg_catalog.pg_constraint
          WHERE conrelid = 'public.subsidy_item_links'::regclass
            AND conname = 'subsidy_item_links_item_transaction_key' AND contype = 'u'),
  'UNIQUE (subsidy_item_id, transaction_id) exists'
);
SELECT is(
  (SELECT array_agg(confdeltype::text ORDER BY conname) FROM pg_catalog.pg_constraint
   WHERE conrelid = 'public.subsidy_item_links'::regclass AND contype = 'f'
     AND confrelid IN ('public.subsidy_items'::regclass, 'public.transactions'::regclass)),
  ARRAY['r', 'r'],
  'item and transaction foreign keys are ON DELETE RESTRICT'
);
SELECT has_index('public', 'subsidy_item_links', 'subsidy_item_links_transaction_id_idx', 'transaction_id', 'transaction_id is indexed');

-- ---------------------------------------------------------------------------
-- Privileges and RLS
-- ---------------------------------------------------------------------------
SELECT ok(has_table_privilege('authenticated', 'public.subsidy_item_links', 'SELECT'), 'authenticated can SELECT links');
SELECT ok(
  NOT has_table_privilege('authenticated', 'public.subsidy_item_links', 'INSERT')
  AND NOT has_table_privilege('authenticated', 'public.subsidy_item_links', 'UPDATE')
  AND NOT has_table_privilege('authenticated', 'public.subsidy_item_links', 'DELETE')
  AND NOT has_table_privilege('authenticated', 'public.subsidy_item_links', 'TRUNCATE'),
  'authenticated has no write privilege on links'
);
SELECT ok(
  NOT has_table_privilege('anon', 'public.subsidy_item_links', 'SELECT')
  AND NOT has_table_privilege('anon', 'public.subsidy_item_links', 'INSERT')
  AND NOT has_table_privilege('anon', 'public.subsidy_item_links', 'UPDATE')
  AND NOT has_table_privilege('anon', 'public.subsidy_item_links', 'DELETE'),
  'anon has no privilege on links'
);
SELECT ok(
  NOT has_table_privilege('service_role', 'public.subsidy_item_links', 'SELECT')
  AND NOT has_table_privilege('service_role', 'public.subsidy_item_links', 'INSERT')
  AND NOT has_table_privilege('service_role', 'public.subsidy_item_links', 'UPDATE')
  AND NOT has_table_privilege('service_role', 'public.subsidy_item_links', 'DELETE'),
  'service_role has no privilege on links'
);
SELECT ok(
  (SELECT relrowsecurity FROM pg_catalog.pg_class WHERE oid = 'public.subsidy_item_links'::regclass),
  'RLS is enabled on links'
);
SELECT policies_are(
  'public', 'subsidy_item_links',
  ARRAY[
    'subsidy_item_links_select_visible',
    'visibility_subsidy_item_links_select',
    'temp_password_gate_subsidy_item_links'
  ],
  'links have exactly the three specified policies'
);

-- ---------------------------------------------------------------------------
-- Triggers
-- ---------------------------------------------------------------------------
SELECT has_trigger('public', 'subsidy_item_links', 'audit_row_change', 'links are audited');
SELECT has_trigger('public', 'subsidy_item_links', 'subsidy_item_links_invariants', 'links invariant trigger exists');
SELECT has_trigger('public', 'transactions', 'guard_transactions_subsidy_links', 'transactions link guard exists');
SELECT has_trigger('public', 'transactions', 'transactions_subsidy_link_invariants', 'transactions invariant trigger exists');
SELECT has_trigger('public', 'subsidy_items', 'guard_subsidy_items_ledger_mode', 'subsidy_items ledger-mode guard exists');
SELECT has_trigger('public', 'subsidy_items', 'subsidy_items_link_invariants', 'subsidy_items invariant trigger exists');
SELECT is(
  (SELECT count(*) FROM pg_catalog.pg_trigger
   WHERE tgname IN ('subsidy_item_links_invariants', 'transactions_subsidy_link_invariants', 'subsidy_items_link_invariants')
     AND tgdeferrable AND tginitdeferred),
  3::bigint,
  'invariant triggers are DEFERRABLE INITIALLY DEFERRED'
);

-- ---------------------------------------------------------------------------
-- Helper functions
-- ---------------------------------------------------------------------------
SELECT is(
  (SELECT count(*) FROM pg_catalog.pg_proc AS p
   WHERE p.oid IN (
       'private.subsidy_linked_ledger_enabled()'::regprocedure,
       'private.subsidy_item_has_links(uuid)'::regprocedure,
       'private.subsidy_item_is_linked(uuid)'::regprocedure,
       'private.transaction_subsidy_link_state(uuid)'::regprocedure,
       'private.assert_subsidy_link_invariants(uuid)'::regprocedure,
       'private.check_subsidy_item_link_row()'::regprocedure,
       'private.check_transaction_subsidy_links()'::regprocedure,
       'private.check_subsidy_item_links()'::regprocedure
     )
     AND p.prosecdef
     AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
     AND p.proconfig = ARRAY['search_path=""']::text[]),
  8::bigint,
  'private link helpers are postgres-owned SECURITY DEFINER with an empty search_path'
);
SELECT is(
  (SELECT count(*) FROM pg_catalog.pg_proc AS p
   WHERE p.oid IN (
       'public.guard_transactions_subsidy_links()'::regprocedure,
       'public.guard_subsidy_items_ledger_mode()'::regprocedure
     )
     AND NOT p.prosecdef
     AND p.proconfig = ARRAY['search_path=""']::text[]),
  2::bigint,
  'guard trigger functions are SECURITY INVOKER with an empty search_path'
);
SELECT ok(
  NOT has_function_privilege('anon', 'private.subsidy_linked_ledger_enabled()', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'private.subsidy_item_has_links(uuid)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'private.subsidy_item_is_linked(uuid)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'private.transaction_subsidy_link_state(uuid)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'private.assert_subsidy_link_invariants(uuid)', 'EXECUTE'),
  'anon cannot execute the link helpers'
);
SELECT ok(
  has_function_privilege('authenticated', 'private.subsidy_linked_ledger_enabled()', 'EXECUTE')
  AND has_function_privilege('authenticated', 'private.subsidy_item_has_links(uuid)', 'EXECUTE')
  AND has_function_privilege('authenticated', 'private.subsidy_item_is_linked(uuid)', 'EXECUTE')
  AND has_function_privilege('authenticated', 'private.transaction_subsidy_link_state(uuid)', 'EXECUTE'),
  'authenticated can execute the guard helpers used by invoker triggers'
);
SELECT ok(
  NOT has_function_privilege('authenticated', 'private.assert_subsidy_link_invariants(uuid)', 'EXECUTE')
  AND NOT has_function_privilege('service_role', 'private.assert_subsidy_link_invariants(uuid)', 'EXECUTE')
  AND NOT has_function_privilege('authenticated', 'private.check_subsidy_item_link_row()', 'EXECUTE'),
  'API roles cannot execute the invariant functions'
);

SELECT is(
  (SELECT value FROM public.system_config WHERE key = 'subsidy_linked_ledger_enabled'),
  'false',
  'the feature flag row exists and is off'
);
SELECT ok(NOT private.subsidy_linked_ledger_enabled(), 'flag reader returns false by default');

SELECT ok(
  pg_catalog.strpos(
    pg_catalog.pg_get_functiondef('public.delete_group_year_data(uuid,integer)'::regprocedure),
    'public.is_tier7()'
  ) > 0,
  'delete_group_year_data keeps the Tier 7 guard'
);
SELECT ok(
  pg_catalog.strpos(
    pg_catalog.pg_get_functiondef('public.delete_group_year_data(uuid,integer)'::regprocedure),
    'subsidy_item_links'
  ) > 0,
  'delete_group_year_data checks subsidy links'
);
SELECT ok(
  (SELECT p.prosecdef AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
     AND p.proconfig = ARRAY['search_path=""']::text[]
   FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'public.delete_group_year_data(uuid,integer)'::regprocedure),
  'delete_group_year_data stays a postgres-owned definer with an empty search_path'
);
SELECT ok(
  has_function_privilege('authenticated', 'public.delete_group_year_data(uuid,integer)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.delete_group_year_data(uuid,integer)', 'EXECUTE'),
  'delete_group_year_data ACL is unchanged'
);

-- ---------------------------------------------------------------------------
-- Defaults on owner insert and audit rows for links
-- ---------------------------------------------------------------------------
INSERT INTO auth.users (id, email) VALUES
  ('f9040000-0000-4000-8000-000000000001', 'pr4-schema-member@example.test');
INSERT INTO public.profiles (id, name, student_number, grade) VALUES
  ('f9040000-0000-4000-8000-000000000001', 'PR4 schema member', '9904001', 1)
ON CONFLICT (id) DO NOTHING;
INSERT INTO public.fiscal_years (year, start_date, end_date, is_current)
VALUES (2091, DATE '2091-04-01', DATE '2092-03-31', false);
INSERT INTO public.accounting_groups (id, name, type)
VALUES ('f9040200-0000-4000-8000-000000000001', 'PR4 schema group', 'general');

INSERT INTO public.subsidy_items (
  id, category, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, justification, status
) VALUES (
  'f9040400-0000-4000-8000-000000000001', 'activity', 'equipment',
  'f9040200-0000-4000-8000-000000000001', 'f9040000-0000-4000-8000-000000000001',
  2091, 'PR4 owner default', 1000, 'reason', 'approved'
);
SELECT is(
  (SELECT ledger_mode || '/' || filing_locked::text FROM public.subsidy_items
   WHERE id = 'f9040400-0000-4000-8000-000000000001'),
  'legacy_virtual/false',
  'an owner insert that omits both columns gets legacy_virtual and false'
);

INSERT INTO public.subsidy_items (
  id, category, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, justification, status, ledger_mode
) VALUES (
  'f9040400-0000-4000-8000-000000000002', 'activity', 'equipment',
  'f9040200-0000-4000-8000-000000000001', 'f9040000-0000-4000-8000-000000000001',
  2091, 'PR4 audit item', 1000, 'reason', 'approved', 'linked'
);
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, approval_status, created_by, transaction_kind
) VALUES (
  'f9040500-0000-4000-8000-000000000001', DATE '2091-05-01', -1000, 'PR4 audit purchase',
  'f9040200-0000-4000-8000-000000000001', 2091,
  (SELECT id FROM public.financial_accounts WHERE name = '金庫' LIMIT 1),
  'pending', 'f9040000-0000-4000-8000-000000000001', 'expense'
);
INSERT INTO public.subsidy_item_links (
  id, subsidy_item_id, transaction_id, role, allocated_amount, created_by
) VALUES (
  'f9040600-0000-4000-8000-000000000001', 'f9040400-0000-4000-8000-000000000002',
  'f9040500-0000-4000-8000-000000000001', 'purchase', 800,
  'f9040000-0000-4000-8000-000000000001'
);
UPDATE public.subsidy_item_links SET allocated_amount = 900
WHERE id = 'f9040600-0000-4000-8000-000000000001';
SELECT lives_ok($$SET CONSTRAINTS ALL IMMEDIATE$$, 'a valid link passes the invariants');
SET CONSTRAINTS ALL DEFERRED;
DELETE FROM public.subsidy_item_links WHERE id = 'f9040600-0000-4000-8000-000000000001';

SELECT is(
  ARRAY(SELECT action FROM public.audit_logs
        WHERE table_name = 'subsidy_item_links'
          AND record_id = 'f9040600-0000-4000-8000-000000000001'
          AND source = 'db_trigger'
        ORDER BY action),
  ARRAY['DELETE', 'INSERT', 'UPDATE'],
  'link INSERT, UPDATE and DELETE write trusted audit rows keyed by id'
);
SELECT is(
  (SELECT (new_data ->> 'allocated_amount')::integer FROM public.audit_logs
   WHERE table_name = 'subsidy_item_links'
     AND record_id = 'f9040600-0000-4000-8000-000000000001'
     AND action = 'UPDATE'),
  900,
  'link audit row carries the new snapshot'
);

SELECT * FROM finish();
ROLLBACK;
