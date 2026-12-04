BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT plan(66);

SELECT ok(
  (SELECT a.atttypid = 'text'::regtype
   FROM pg_catalog.pg_attribute AS a
   WHERE a.attrelid = 'public.audit_logs'::regclass
     AND a.attname = 'record_id'
     AND NOT a.attisdropped),
  'audit record IDs use text'
);
SELECT ok(
  (SELECT a.attnotnull
   FROM pg_catalog.pg_attribute AS a
   WHERE a.attrelid = 'public.audit_logs'::regclass
     AND a.attname = 'record_id'
     AND NOT a.attisdropped),
  'audit record IDs remain NOT NULL'
);
SELECT is(
  (SELECT pg_catalog.count(*)
   FROM pg_catalog.pg_index AS i
   WHERE i.indrelid = 'public.audit_logs'::regclass
     AND i.indisvalid
     AND i.indexrelid IN (
       pg_catalog.to_regclass('public.idx_audit_logs_table_record'),
       pg_catalog.to_regclass('public.idx_audit_logs_changed_at'),
       pg_catalog.to_regclass('public.idx_audit_logs_changed_by')
     )),
  3::bigint,
  'audit log lookup indexes remain valid after record_id conversion'
);
SELECT ok(
  (SELECT NOT a.attnotnull
   FROM pg_catalog.pg_attribute AS a
   WHERE a.attrelid = 'public.audit_logs'::regclass
     AND a.attname = 'actor_label'
     AND NOT a.attisdropped),
  'actor_label is nullable for historical rows'
);
SELECT is(
  (SELECT pg_catalog.count(*)
   FROM pg_catalog.pg_trigger AS t
   WHERE t.tgname = 'audit_row_change'
     AND NOT t.tgisinternal
     AND t.tgrelid IN (
       'public.transactions'::regclass, 'public.subsidy_items'::regclass,
       'public.budgets'::regclass, 'public.user_roles'::regclass,
       'public.profiles'::regclass, 'public.financial_accounts'::regclass,
       'public.accounting_groups'::regclass, 'public.fiscal_years'::regclass,
       'public.roles'::regclass, 'public.system_config'::regclass
     )),
  10::bigint,
  'the shared row trigger is attached to exactly ten audited tables'
);
SELECT ok(
  NOT EXISTS (
    SELECT 1
    FROM pg_catalog.unnest(ARRAY[
      'transactions', 'subsidy_items', 'budgets', 'user_roles', 'profiles',
      'financial_accounts', 'accounting_groups', 'fiscal_years', 'roles', 'system_config'
    ]) AS tables(table_name)
    CROSS JOIN pg_catalog.unnest(ARRAY['anon', 'authenticated', 'service_role']) AS roles(role_name)
    WHERE pg_catalog.has_table_privilege(roles.role_name, 'public.' || tables.table_name, 'TRUNCATE')
  ),
  'API roles have no TRUNCATE privilege on audited tables'
);

INSERT INTO public.audit_logs (
  id, table_name, record_id, action, old_data, new_data, changed_by,
  changed_at, source, actor_kind, actor_label, operation_id
)
VALUES (
  'a5100000-0000-4000-8000-000000000001',
  'profiles',
  'e9010000-0000-4000-8000-000000000001',
  'UPDATE',
  '{"name":"Before migration"}',
  '{"name":"After migration"}',
  NULL,
  TIMESTAMPTZ '2026-12-03 08:00:00+00',
  'legacy',
  'unknown',
  NULL,
  NULL
);
SELECT is(
  (SELECT record_id FROM public.audit_logs WHERE id = 'a5100000-0000-4000-8000-000000000001'),
  'e9010000-0000-4000-8000-000000000001',
  'UUID-shaped audit IDs retain their text representation'
);
SELECT ok(
  (SELECT table_name = 'profiles'
          AND record_id = 'e9010000-0000-4000-8000-000000000001'
          AND action = 'UPDATE'
          AND old_data = '{"name":"Before migration"}'::jsonb
          AND new_data = '{"name":"After migration"}'::jsonb
          AND changed_by IS NULL
          AND changed_at = TIMESTAMPTZ '2026-12-03 08:00:00+00'
          AND actor_kind = 'unknown'
          AND actor_label IS NULL
          AND source = 'legacy'
          AND operation_id IS NULL
   FROM public.audit_logs WHERE id = 'a5100000-0000-4000-8000-000000000001'),
  'legacy-shaped audit fixture retains snapshots, timestamp, and provenance values'
);
SELECT ok(
  EXISTS (
    SELECT 1
    FROM public.fiscal_years AS fiscal_year
    JOIN public.audit_logs AS audit
      ON audit.table_name = 'fiscal_years'
     AND audit.record_id = fiscal_year.year::text
     AND audit.action = 'INSERT'
     AND audit.new_data = pg_catalog.to_jsonb(fiscal_year)
    WHERE fiscal_year.year = 2026
  ),
  'seeded fiscal-year audit key and snapshot still match the seeded row'
);

DO $$
DECLARE
  j bigint;
  replacement integer;
BEGIN
  FOR replacement IN 1..2 LOOP
    FOR j IN
      SELECT jobid FROM cron.job WHERE jobname = 'update-fiscal-year'
    LOOP
      PERFORM cron.unschedule(j);
    END LOOP;
    PERFORM cron.schedule(
      'update-fiscal-year',
      '0 15 31 3 *',
      'SELECT private.rollover_fiscal_year();'
    );
  END LOOP;
END;
$$;
SELECT is(
  (SELECT pg_catalog.count(*) FROM cron.job
   WHERE jobname = 'update-fiscal-year' AND active),
  1::bigint,
  'repeated replacement leaves one active fiscal-year cron job'
);
SELECT is(
  (SELECT username FROM cron.job
   WHERE jobname = 'update-fiscal-year' AND active),
  'postgres',
  'fiscal-year cron job is owned by postgres'
);
SELECT is(
  (SELECT schedule FROM cron.job
   WHERE jobname = 'update-fiscal-year' AND active),
  '0 15 31 3 *',
  'fiscal-year cron job preserves its schedule'
);
SELECT is(
  (SELECT command FROM cron.job
   WHERE jobname = 'update-fiscal-year' AND active),
  'SELECT private.rollover_fiscal_year();',
  'fiscal-year cron job calls the private database rollover'
);

INSERT INTO public.accounting_groups (id, name, type)
VALUES ('a5110000-0000-4000-8000-000000000001', 'Expansion group', 'general');
SELECT is(
  (SELECT record_id FROM public.audit_logs
   WHERE table_name = 'accounting_groups' AND action = 'INSERT'
     AND record_id = 'a5110000-0000-4000-8000-000000000001'),
  'a5110000-0000-4000-8000-000000000001',
  'accounting-group UUID key is stored as text'
);
SELECT ok(
  (SELECT new_data ?& ARRAY['id', 'name', 'type', 'is_active', 'created_at', 'updated_at']
   FROM public.audit_logs WHERE table_name = 'accounting_groups'
     AND record_id = 'a5110000-0000-4000-8000-000000000001' AND action = 'INSERT'),
  'accounting-group inserts keep full snapshots'
);
UPDATE public.accounting_groups SET name = 'Expansion group updated'
WHERE id = 'a5110000-0000-4000-8000-000000000001';
SELECT ok(
  (SELECT old_data ->> 'name' = 'Expansion group'
          AND new_data ->> 'name' = 'Expansion group updated'
   FROM public.audit_logs WHERE table_name = 'accounting_groups'
     AND record_id = 'a5110000-0000-4000-8000-000000000001' AND action = 'UPDATE'),
  'accounting-group updates retain old and new values'
);
UPDATE public.accounting_groups SET updated_at = updated_at + interval '1 second'
WHERE id = 'a5110000-0000-4000-8000-000000000001';
UPDATE public.accounting_groups SET name = name
WHERE id = 'a5110000-0000-4000-8000-000000000001';
SELECT is(
  (SELECT pg_catalog.count(*) FROM public.audit_logs
   WHERE table_name = 'accounting_groups'
     AND record_id = 'a5110000-0000-4000-8000-000000000001'
     AND action IN ('INSERT', 'UPDATE', 'DELETE')),
  2::bigint,
  'accounting-group no-op and updated_at-only writes are ignored'
);
DELETE FROM public.accounting_groups WHERE id = 'a5110000-0000-4000-8000-000000000001';
SELECT ok(
  (SELECT pg_catalog.count(*) = 3 FROM public.audit_logs
   WHERE table_name = 'accounting_groups'
     AND record_id = 'a5110000-0000-4000-8000-000000000001'
     AND action IN ('INSERT', 'UPDATE', 'DELETE'))
  AND EXISTS (
    SELECT 1 FROM public.audit_logs
    WHERE table_name = 'accounting_groups'
      AND record_id = 'a5110000-0000-4000-8000-000000000001'
      AND action = 'DELETE'
      AND old_data ?& ARRAY['id', 'name', 'type', 'is_active', 'created_at', 'updated_at']
  ),
  'accounting-group delete keeps the full OLD snapshot'
);

INSERT INTO public.financial_accounts (id, name, type)
VALUES ('a5120000-0000-4000-8000-000000000001', 'Expansion wallet', 'cash');
UPDATE public.financial_accounts SET name = 'Expansion wallet updated'
WHERE id = 'a5120000-0000-4000-8000-000000000001';
UPDATE public.financial_accounts SET updated_at = updated_at + interval '1 second'
WHERE id = 'a5120000-0000-4000-8000-000000000001';
SELECT ok(
  (SELECT new_data ?& ARRAY['id', 'name', 'type', 'is_active', 'display_order', 'created_at', 'updated_at']
   FROM public.audit_logs WHERE table_name = 'financial_accounts'
     AND record_id = 'a5120000-0000-4000-8000-000000000001' AND action = 'INSERT'),
  'financial-account inserts keep full snapshots'
);
SELECT is(
  (SELECT pg_catalog.count(*) FROM public.audit_logs
   WHERE table_name = 'financial_accounts'
     AND record_id = 'a5120000-0000-4000-8000-000000000001'
     AND action IN ('INSERT', 'UPDATE', 'DELETE')),
  2::bigint,
  'financial-account update is captured and timestamp-only update is ignored'
);
DELETE FROM public.financial_accounts WHERE id = 'a5120000-0000-4000-8000-000000000001';
SELECT ok(
  (SELECT pg_catalog.count(*) = 3 FROM public.audit_logs
   WHERE table_name = 'financial_accounts'
     AND record_id = 'a5120000-0000-4000-8000-000000000001'
     AND action IN ('INSERT', 'UPDATE', 'DELETE'))
  AND EXISTS (
    SELECT 1 FROM public.audit_logs
    WHERE table_name = 'financial_accounts'
      AND record_id = 'a5120000-0000-4000-8000-000000000001'
      AND action = 'DELETE'
      AND old_data ?& ARRAY['id', 'name', 'type', 'is_active', 'display_order', 'created_at', 'updated_at']
  ),
  'financial-account delete keeps the full OLD snapshot'
);

INSERT INTO public.fiscal_years (year, start_date, end_date, is_current)
VALUES (2230, DATE '2230-04-01', DATE '2231-03-31', false);
UPDATE public.fiscal_years SET end_date = DATE '2231-03-30' WHERE year = 2230;
UPDATE public.fiscal_years SET start_date = start_date WHERE year = 2230;
SELECT is(
  (SELECT record_id FROM public.audit_logs
   WHERE table_name = 'fiscal_years' AND action = 'INSERT' AND record_id = '2230'),
  '2230',
  'integer fiscal-year key is stored as exact text'
);
SELECT ok(
  (SELECT new_data ?& ARRAY['year', 'start_date', 'end_date', 'is_current', 'created_at']
   FROM public.audit_logs WHERE table_name = 'fiscal_years'
     AND record_id = '2230' AND action = 'INSERT'),
  'fiscal-year inserts keep full snapshots'
);
SELECT is(
  (SELECT pg_catalog.count(*) FROM public.audit_logs
   WHERE table_name = 'fiscal_years' AND record_id = '2230' AND action IN ('INSERT', 'UPDATE')),
  2::bigint,
  'fiscal-year no-op updates are ignored'
);
UPDATE public.fiscal_years SET year = 2231 WHERE year = 2230;
SELECT ok(
  (SELECT record_id = '2231'
          AND old_data ->> 'year' = '2230'
          AND new_data ->> 'year' = '2231'
   FROM public.audit_logs WHERE table_name = 'fiscal_years'
     AND action = 'UPDATE' AND record_id = '2231'),
  'fiscal-year primary-key changes retain OLD and NEW key evidence'
);
DELETE FROM public.fiscal_years WHERE year = 2231;
SELECT ok(
  (SELECT pg_catalog.count(*) = 4 FROM public.audit_logs
   WHERE table_name = 'fiscal_years' AND record_id IN ('2230', '2231')
     AND action IN ('INSERT', 'UPDATE', 'DELETE'))
  AND EXISTS (
    SELECT 1 FROM public.audit_logs
    WHERE table_name = 'fiscal_years' AND record_id = '2231' AND action = 'DELETE'
      AND old_data ?& ARRAY['year', 'start_date', 'end_date', 'is_current', 'created_at']
  ),
  'fiscal-year delete keeps the full OLD snapshot and integer key'
);

INSERT INTO public.roles (id, name, type)
VALUES ('a5130000-0000-4000-8000-000000000001', 'Expansion role', 'general');
UPDATE public.roles SET name = 'Expansion role updated'
WHERE id = 'a5130000-0000-4000-8000-000000000001';
DELETE FROM public.roles WHERE id = 'a5130000-0000-4000-8000-000000000001';
SELECT ok(
  (SELECT new_data ?& ARRAY['id', 'name', 'type', 'accounting_group_id', 'created_at']
   FROM public.audit_logs WHERE table_name = 'roles'
     AND record_id = 'a5130000-0000-4000-8000-000000000001' AND action = 'INSERT'),
  'role inserts keep full snapshots'
);
SELECT ok(
  (SELECT pg_catalog.count(*) = 3 FROM public.audit_logs
   WHERE table_name = 'roles' AND record_id = 'a5130000-0000-4000-8000-000000000001'
     AND action IN ('INSERT', 'UPDATE', 'DELETE'))
  AND EXISTS (
    SELECT 1 FROM public.audit_logs
    WHERE table_name = 'roles' AND record_id = 'a5130000-0000-4000-8000-000000000001'
      AND action = 'DELETE'
      AND old_data ?& ARRAY['id', 'name', 'type', 'accounting_group_id', 'created_at']
  ),
  'role delete keeps the full OLD snapshot'
);

INSERT INTO public.system_config (key, value, description)
VALUES ('audit-expansion/設定', 'before', 'Expansion fixture');
UPDATE public.system_config SET value = 'after'
WHERE key = 'audit-expansion/設定';
UPDATE public.system_config SET value = value
WHERE key = 'audit-expansion/設定';
SELECT ok(
  (SELECT new_data ?& ARRAY['key', 'value', 'description']
   FROM public.audit_logs WHERE table_name = 'system_config'
     AND record_id = 'audit-expansion/設定' AND action = 'INSERT'),
  'system-config inserts keep full snapshots with arbitrary text keys'
);
SELECT is(
  (SELECT pg_catalog.count(*) FROM public.audit_logs
   WHERE table_name = 'system_config' AND record_id = 'audit-expansion/設定'
     AND action IN ('INSERT', 'UPDATE', 'DELETE')),
  2::bigint,
  'system-config no-op updates are ignored'
);
UPDATE public.system_config SET key = 'audit-expansion/設定-v2'
WHERE key = 'audit-expansion/設定';
SELECT ok(
  (SELECT record_id = 'audit-expansion/設定-v2'
          AND old_data ->> 'key' = 'audit-expansion/設定'
          AND new_data ->> 'key' = 'audit-expansion/設定-v2'
   FROM public.audit_logs WHERE table_name = 'system_config'
     AND action = 'UPDATE' AND record_id = 'audit-expansion/設定-v2'),
  'system-config primary-key changes retain OLD and NEW text keys'
);
DELETE FROM public.system_config WHERE key = 'audit-expansion/設定-v2';
SELECT ok(
  (SELECT pg_catalog.count(*) = 4 FROM public.audit_logs
   WHERE table_name = 'system_config'
     AND record_id IN ('audit-expansion/設定', 'audit-expansion/設定-v2')
     AND action IN ('INSERT', 'UPDATE', 'DELETE'))
  AND EXISTS (
    SELECT 1 FROM public.audit_logs
    WHERE table_name = 'system_config' AND record_id = 'audit-expansion/設定-v2'
      AND action = 'DELETE' AND old_data ?& ARRAY['key', 'value', 'description']
  ),
  'system-config delete keeps the full OLD snapshot and text key'
);

INSERT INTO public.fiscal_years (year, start_date, end_date, is_current) VALUES
  (2240, DATE '2240-04-01', DATE '2241-03-31', true),
  (2241, DATE '2241-04-01', DATE '2242-03-31', false),
  (2242, DATE '2242-04-01', DATE '2243-03-31', NULL);
SET LOCAL search_path = pg_catalog;
SELECT pg_catalog.set_config('request.jwt.claims', '{}', true);
SELECT pg_catalog.set_config(
  'test.audit_system_rpc_result',
  private.set_current_fiscal_year(2241)::text,
  true
);
SET LOCAL search_path = "$user", public, extensions;
SELECT is(current_setting('test.audit_system_rpc_result'), 'true', 'postgres scheduler call works with a pg_catalog caller search_path');
SELECT ok(current_user = 'postgres' AND session_user = 'postgres', 'system attribution call runs as the postgres database session');
SELECT ok(
  (SELECT NOT (SELECT is_current FROM public.fiscal_years WHERE year = 2240)
          AND (SELECT is_current FROM public.fiscal_years WHERE year = 2241)
          AND (SELECT is_current IS NULL FROM public.fiscal_years WHERE year = 2242)),
  'private scheduler function resets current flags and leaves NULL flags unchanged'
);
SELECT is(
  (SELECT pg_catalog.count(*) FROM public.audit_logs
   WHERE table_name = 'fiscal_years' AND record_id IN ('2240', '2241')
     AND actor_kind = 'system' AND actor_label = 'update-fiscal-year'
     AND changed_by IS NULL AND source = 'db_trigger'),
  2::bigint,
  'postgres scheduler call receives the fixed system label for both transitions'
);
SELECT is(
  (SELECT pg_catalog.count(*) FROM private.audit_system_context),
  0::bigint,
  'system context is removed before successful RPC return'
);

SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claims', '{"sub":"a5140000-0000-4000-8000-000000000001","role":"service_role"}', true);
UPDATE public.fiscal_years SET end_date = DATE '2242-03-30' WHERE year = 2241;
RESET ROLE;
SELECT pg_catalog.set_config('request.jwt.claims', '{}', true);
SELECT is(
  (SELECT actor_kind = 'service' AND changed_by IS NULL AND actor_label IS NULL
   FROM public.audit_logs WHERE table_name = 'fiscal_years' AND record_id = '2241'
     AND action = 'UPDATE' AND new_data ->> 'end_date' = '2242-03-30'),
  true,
  'same-transaction raw service fiscal write after scheduler call stays service-attributed'
);

SELECT throws_ok(
  $$SELECT private.set_current_fiscal_year(2299)$$,
  'P0002',
  'Fiscal year 2299 does not exist',
  'missing fiscal year raises P0002'
);
SELECT ok(
  (SELECT NOT (SELECT is_current FROM public.fiscal_years WHERE year = 2240)
          AND (SELECT is_current FROM public.fiscal_years WHERE year = 2241)
          AND (SELECT is_current IS NULL FROM public.fiscal_years WHERE year = 2242)),
  'missing fiscal year leaves all current flags unchanged'
);
SELECT is(
  (SELECT pg_catalog.count(*) FROM public.audit_logs
   WHERE table_name = 'fiscal_years' AND record_id = '2299'),
  0::bigint,
  'missing fiscal year creates no audit event'
);
SELECT is(
  (SELECT pg_catalog.count(*) FROM private.audit_system_context),
  0::bigint,
  'missing fiscal year creates no system context'
);

SELECT is(private.set_current_fiscal_year(2241), true, 'setting the already-current year preserves reset-then-set behavior');
SELECT throws_ok($$SELECT private.set_current_fiscal_year(NULL)$$, '22023', 'Fiscal year is required', 'scheduler function rejects a null year');
SELECT is(
  (SELECT pg_catalog.count(*) FROM public.audit_logs
   WHERE table_name = 'fiscal_years' AND record_id IN ('2240', '2241')
     AND actor_kind = 'system' AND actor_label = 'update-fiscal-year'),
  4::bigint,
  'already-current target still produces both state transitions'
);

SET LOCAL ROLE anon;
SELECT pg_catalog.set_config('request.jwt.claims', '{"role":"service_role"}', true);
SELECT throws_ok($$SELECT private.set_current_fiscal_year(2240)$$, '42501', NULL, 'anon cannot execute the private year setter even with a forged service claim');
SELECT throws_ok($$SELECT private.rollover_fiscal_year()$$, '42501', NULL, 'anon cannot execute the private rollover even with a forged service claim');
SELECT throws_ok($$INSERT INTO private.audit_system_context (transaction_id, label) VALUES (pg_catalog.txid_current(), 'update-fiscal-year')$$, '42501', NULL, 'anon cannot insert system context');
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claims', '{"role":"service_role"}', true);
SELECT throws_ok($$SELECT private.set_current_fiscal_year(2240)$$, '42501', NULL, 'authenticated cannot execute the private year setter with a forged service claim');
SELECT throws_ok($$SELECT private.rollover_fiscal_year()$$, '42501', NULL, 'authenticated cannot execute the private rollover with a forged service claim');
SELECT throws_ok($$INSERT INTO private.audit_system_context (transaction_id, label) VALUES (pg_catalog.txid_current(), 'update-fiscal-year')$$, '42501', NULL, 'authenticated cannot insert system context');
RESET ROLE;
SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claims', '{"role":"service_role"}', true);
SELECT throws_ok($$SELECT private.set_current_fiscal_year(2240)$$, '42501', NULL, 'service_role cannot execute the private year setter');
SELECT throws_ok($$SELECT private.rollover_fiscal_year()$$, '42501', NULL, 'service_role cannot execute the private rollover');
SELECT throws_ok($$INSERT INTO private.audit_system_context (transaction_id, label) VALUES (pg_catalog.txid_current(), 'update-fiscal-year')$$, '42501', NULL, 'service_role cannot insert system context');
RESET ROLE;
SELECT pg_catalog.set_config('request.jwt.claims', '{}', true);

SELECT is(
  (EXTRACT(YEAR FROM ((TIMESTAMPTZ '2026-03-31 14:59:59+00' AT TIME ZONE 'Asia/Tokyo') - INTERVAL '3 months')))::integer,
  2025,
  'JST rollover formula returns the prior year immediately before April 1'
);
SELECT is(
  (EXTRACT(YEAR FROM ((TIMESTAMPTZ '2026-03-31 15:00:00+00' AT TIME ZONE 'Asia/Tokyo') - INTERVAL '3 months')))::integer,
  2026,
  'JST rollover formula returns the new year at April 1 midnight'
);
SELECT is(
  (EXTRACT(YEAR FROM ((TIMESTAMPTZ '2026-01-01 00:00:00+00' AT TIME ZONE 'Asia/Tokyo') - INTERVAL '3 months')))::integer,
  2025,
  'JST rollover formula returns the prior fiscal year in January'
);
SET LOCAL TIME ZONE 'Pacific/Honolulu';
SELECT is(
  (EXTRACT(YEAR FROM ((TIMESTAMPTZ '2026-03-31 15:00:00+00' AT TIME ZONE 'Asia/Tokyo') - INTERVAL '3 months')))::integer,
  2026,
  'JST rollover formula is independent of the session timezone'
);
SET LOCAL TIME ZONE 'UTC';

INSERT INTO private.audit_system_context (transaction_id, label)
VALUES (pg_catalog.txid_current(), 'update-fiscal-year');
UPDATE public.system_config SET value = 'marker non-fiscal write'
WHERE key = 'accounting_user_id';
SELECT ok(
  (SELECT actor_kind = 'unknown' AND actor_label IS NULL AND changed_by IS NULL
   FROM public.audit_logs WHERE table_name = 'system_config'
     AND record_id = 'accounting_user_id'
     AND new_data ->> 'value' = 'marker non-fiscal write'),
  'a marker never gives a non-fiscal write system attribution'
);

SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claims', '{"role":"service_role"}', true);
UPDATE public.fiscal_years SET end_date = DATE '2242-03-29' WHERE year = 2241;
RESET ROLE;
SELECT pg_catalog.set_config('request.jwt.claims', '{}', true);
SELECT ok(
  (SELECT actor_kind = 'service' AND actor_label IS NULL AND changed_by IS NULL
   FROM public.audit_logs WHERE table_name = 'fiscal_years' AND record_id = '2241'
     AND action = 'UPDATE' AND new_data ->> 'end_date' = '2242-03-29'),
  'a marker plus raw service fiscal write remains service-attributed'
);

SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config(
  'request.jwt.claims',
  '{"sub":"9701edd2-bd9d-4d57-9dd6-7235686103bf","role":"authenticated"}',
  true
);
UPDATE public.fiscal_years SET end_date = DATE '2242-03-28' WHERE year = 2241;
RESET ROLE;
SELECT pg_catalog.set_config('request.jwt.claims', '{}', true);
SELECT ok(
  (SELECT actor_kind = 'user' AND actor_label IS NULL
          AND changed_by = '9701edd2-bd9d-4d57-9dd6-7235686103bf'::uuid
   FROM public.audit_logs WHERE table_name = 'fiscal_years' AND record_id = '2241'
     AND action = 'UPDATE' AND new_data ->> 'end_date' = '2242-03-28'),
  'a service database role with mismatched authenticated claims cannot obtain system attribution'
);
SELECT is(
  (SELECT pg_catalog.count(*) FROM private.audit_system_context),
  1::bigint,
  'manually inserted context remains isolated until postgres removes it'
);
DELETE FROM private.audit_system_context WHERE transaction_id = pg_catalog.txid_current();
SELECT pg_catalog.set_config('request.jwt.claims', '{}', true);

CREATE FUNCTION pg_temp.reject_system_fiscal_audit() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.table_name = 'fiscal_years'
     AND NEW.actor_label = 'update-fiscal-year'
     AND NEW.record_id = '2240' THEN
    RAISE EXCEPTION 'forced system audit failure';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER reject_system_fiscal_audit BEFORE INSERT ON public.audit_logs
FOR EACH ROW EXECUTE FUNCTION pg_temp.reject_system_fiscal_audit();
SELECT throws_ok($$SELECT private.set_current_fiscal_year(2240)$$, 'P0001', 'forced system audit failure', 'audit failure aborts the system function');
SELECT ok(
  (SELECT NOT (SELECT is_current FROM public.fiscal_years WHERE year = 2240)
          AND (SELECT is_current FROM public.fiscal_years WHERE year = 2241)),
  'audit failure rolls back fiscal-year flag changes'
);
SELECT is(
  (SELECT pg_catalog.count(*) FROM private.audit_system_context),
  0::bigint,
  'audit failure rolls back system context'
);
SELECT is(
  (SELECT pg_catalog.count(*) FROM public.audit_logs
   WHERE table_name = 'fiscal_years' AND record_id IN ('2240', '2241')
     AND actor_kind = 'system' AND actor_label = 'update-fiscal-year'),
  4::bigint,
  'audit failure leaves no partial system events'
);

SELECT * FROM finish();
ROLLBACK;
