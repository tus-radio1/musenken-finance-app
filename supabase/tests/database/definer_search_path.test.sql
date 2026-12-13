BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT plan(27);

SELECT ok(
  NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_proc AS p
    JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.prosecdef
      AND NOT EXISTS (
        SELECT 1
        FROM pg_catalog.unnest(p.proconfig) AS setting(value)
        WHERE setting.value LIKE 'search_path=%'
      )
  ),
  'all public SECURITY DEFINER functions have search_path; offenders: ' ||
    COALESCE((
      SELECT pg_catalog.string_agg(p.oid::regprocedure::text, ', ' ORDER BY p.oid)
      FROM pg_catalog.pg_proc AS p
      JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.prosecdef
        AND NOT EXISTS (
          SELECT 1
          FROM pg_catalog.unnest(p.proconfig) AS setting(value)
          WHERE setting.value LIKE 'search_path=%'
        )
    ), '(none)')
);

SELECT is(
  (SELECT p.proconfig FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'public.is_admin()'::regprocedure),
  ARRAY['search_path=""']::text[],
  'is_admin has an empty search_path'
);
SELECT is(
  (SELECT p.proconfig FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'public.has_role(text)'::regprocedure),
  ARRAY['search_path=""']::text[],
  'has_role has an empty search_path'
);
SELECT is(
  (SELECT p.proconfig FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'public.is_club_group(uuid)'::regprocedure),
  ARRAY['search_path=""']::text[],
  'is_club_group has an empty search_path'
);
SELECT is(
  (SELECT p.proconfig FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'private.set_current_fiscal_year(integer)'::regprocedure),
  ARRAY['search_path=""']::text[],
  'private.set_current_fiscal_year has an empty search_path'
);
SELECT is(
  (SELECT pg_catalog.pg_get_userbyid(p.proowner) FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'private.set_current_fiscal_year(integer)'::regprocedure),
  'postgres',
  'private.set_current_fiscal_year is owned by postgres'
);
SELECT ok(
  (SELECT NOT p.prosecdef FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'private.set_current_fiscal_year(integer)'::regprocedure),
  'private.set_current_fiscal_year uses invoker security'
);
SELECT ok(
  NOT has_function_privilege('anon', 'private.set_current_fiscal_year(integer)', 'EXECUTE')
  AND NOT has_function_privilege('authenticated', 'private.set_current_fiscal_year(integer)', 'EXECUTE')
  AND NOT has_function_privilege('service_role', 'private.set_current_fiscal_year(integer)', 'EXECUTE'),
  'API roles cannot execute private.set_current_fiscal_year'
);
SELECT is(
  (SELECT p.proconfig FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'private.rollover_fiscal_year()'::regprocedure),
  ARRAY['search_path=""']::text[],
  'private.rollover_fiscal_year has an empty search_path'
);
SELECT is(
  (SELECT pg_catalog.pg_get_userbyid(p.proowner) FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'private.rollover_fiscal_year()'::regprocedure),
  'postgres',
  'private.rollover_fiscal_year is owned by postgres'
);
SELECT ok(
  (SELECT NOT p.prosecdef FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'private.rollover_fiscal_year()'::regprocedure),
  'private.rollover_fiscal_year uses invoker security'
);
SELECT ok(
  NOT has_function_privilege('anon', 'private.rollover_fiscal_year()', 'EXECUTE')
  AND NOT has_function_privilege('authenticated', 'private.rollover_fiscal_year()', 'EXECUTE')
  AND NOT has_function_privilege('service_role', 'private.rollover_fiscal_year()', 'EXECUTE'),
  'API roles cannot execute private.rollover_fiscal_year'
);
SELECT ok(
  pg_catalog.to_regprocedure('public.set_current_fiscal_year(integer)') IS NULL,
  'the public fiscal-year RPC is absent'
);
SELECT ok(
  (SELECT pg_catalog.bool_and(pg_catalog.pg_get_userbyid(p.proowner) = 'postgres' AND p.prosecdef)
   FROM pg_catalog.pg_proc AS p
   WHERE p.oid IN (
     'public.initialize_member(uuid,text,text,integer)'::regprocedure,
     'public.update_member(uuid,text,text,integer,uuid[])'::regprocedure,
     'public.retire_member(uuid)'::regprocedure,
     'public.upsert_budget(uuid,integer,integer,integer)'::regprocedure,
     'public.create_fiscal_year_budgets(integer,jsonb)'::regprocedure,
     'public.toggle_accounting_group_active(uuid,boolean)'::regprocedure,
     'public.delete_group_year_data(uuid,integer)'::regprocedure,
     'public.create_accounting_group(text,text,integer,integer,integer)'::regprocedure,
     'public.update_own_subsidy_item(uuid,public.subsidy_status,jsonb)'::regprocedure,
     'public.update_transfer(uuid,integer,integer,date,integer,uuid,uuid,text,text)'::regprocedure,
     'public.delete_transfer(uuid,integer,integer)'::regprocedure
   )),
  'all authenticated mutation RPCs are postgres-owned SECURITY DEFINER functions'
);
SELECT ok(
  (SELECT pg_catalog.bool_and(p.proconfig = ARRAY['search_path=""']::text[])
   FROM pg_catalog.pg_proc AS p
   WHERE p.oid IN (
     'public.initialize_member(uuid,text,text,integer)'::regprocedure,
     'public.update_member(uuid,text,text,integer,uuid[])'::regprocedure,
     'public.retire_member(uuid)'::regprocedure,
     'public.upsert_budget(uuid,integer,integer,integer)'::regprocedure,
     'public.create_fiscal_year_budgets(integer,jsonb)'::regprocedure,
     'public.toggle_accounting_group_active(uuid,boolean)'::regprocedure,
     'public.delete_group_year_data(uuid,integer)'::regprocedure,
     'public.create_accounting_group(text,text,integer,integer,integer)'::regprocedure,
     'public.update_own_subsidy_item(uuid,public.subsidy_status,jsonb)'::regprocedure,
     'public.update_transfer(uuid,integer,integer,date,integer,uuid,uuid,text,text)'::regprocedure,
     'public.delete_transfer(uuid,integer,integer)'::regprocedure
   )),
  'all authenticated mutation RPCs have an empty search_path'
);
SELECT ok(
  (SELECT pg_catalog.bool_and(
      has_function_privilege('authenticated', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('anon', p.oid, 'EXECUTE')
      AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE'))
   FROM pg_catalog.pg_proc AS p
   WHERE p.oid IN (
     'public.initialize_member(uuid,text,text,integer)'::regprocedure,
     'public.update_member(uuid,text,text,integer,uuid[])'::regprocedure,
     'public.retire_member(uuid)'::regprocedure,
     'public.upsert_budget(uuid,integer,integer,integer)'::regprocedure,
     'public.create_fiscal_year_budgets(integer,jsonb)'::regprocedure,
     'public.toggle_accounting_group_active(uuid,boolean)'::regprocedure,
     'public.delete_group_year_data(uuid,integer)'::regprocedure,
     'public.create_accounting_group(text,text,integer,integer,integer)'::regprocedure,
     'public.update_own_subsidy_item(uuid,public.subsidy_status,jsonb)'::regprocedure,
     'public.update_transfer(uuid,integer,integer,date,integer,uuid,uuid,text,text)'::regprocedure,
     'public.delete_transfer(uuid,integer,integer)'::regprocedure
   )),
  'mutation RPC execute grants are limited to authenticated'
);
SELECT is(
  (SELECT pg_catalog.pg_get_userbyid(c.relowner) FROM pg_catalog.pg_class AS c
   WHERE c.oid = 'private.member_initializations'::regclass),
  'postgres', 'private.member_initializations is owned by postgres'
);
SELECT is(
  (SELECT p.proconfig FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'private.audit_row_change()'::regprocedure),
  ARRAY['search_path=""']::text[],
  'private.audit_row_change has an empty search_path'
);
SELECT is(
  (SELECT pg_catalog.pg_get_userbyid(p.proowner) FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'private.audit_row_change()'::regprocedure),
  'postgres',
  'private.audit_row_change is owned by postgres'
);
SELECT ok(NOT has_table_privilege('anon', 'private.audit_system_context', 'SELECT'), 'anon cannot read system context');
SELECT ok(NOT has_table_privilege('authenticated', 'private.audit_system_context', 'INSERT'), 'authenticated cannot insert system context');
SELECT ok(
  NOT (
    has_table_privilege('service_role', 'private.audit_system_context', 'SELECT')
    OR has_table_privilege('service_role', 'private.audit_system_context', 'INSERT')
    OR has_table_privilege('service_role', 'private.audit_system_context', 'UPDATE')
    OR has_table_privilege('service_role', 'private.audit_system_context', 'DELETE')
    OR has_table_privilege('service_role', 'private.audit_system_context', 'TRUNCATE')
  ),
  'service_role cannot access system context directly'
);
SELECT ok(
  NOT has_function_privilege('anon', 'private.audit_row_change()', 'EXECUTE')
  AND NOT has_function_privilege('authenticated', 'private.audit_row_change()', 'EXECUTE')
  AND NOT has_function_privilege('service_role', 'private.audit_row_change()', 'EXECUTE'),
  'API roles cannot execute the private audit trigger function'
);
SELECT is(
  (SELECT pg_catalog.pg_get_userbyid(c.relowner) FROM pg_catalog.pg_class AS c
   WHERE c.oid = 'private.audit_system_context'::regclass),
  'postgres',
  'private.audit_system_context is owned by postgres'
);

INSERT INTO auth.users (id, email)
VALUES ('13000000-0000-4000-8000-000000000001', 'issue130-admin@example.test');
INSERT INTO public.profiles (id, name, student_number, grade)
VALUES ('13000000-0000-4000-8000-000000000001', 'Issue 130 Admin', '9913001', 1);
-- accounting_groups_single_club allows one club row: park the seeded club group
-- so this fixture owns the slot (rolled back with the rest of the test).
UPDATE public.accounting_groups SET type = 'general' WHERE type = 'club';
INSERT INTO public.accounting_groups (id, name, type)
VALUES ('13000000-0000-4000-8000-000000000002', 'Issue 130 club', 'club');
INSERT INTO public.roles (id, name, type)
VALUES ('13000000-0000-4000-8000-000000000003', 'Issue 130 Admin', 'admin');
INSERT INTO public.user_roles (user_id, role_id)
VALUES ('13000000-0000-4000-8000-000000000001', '13000000-0000-4000-8000-000000000003');

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config(
  'request.jwt.claims',
  '{"sub":"13000000-0000-4000-8000-000000000001","role":"authenticated"}',
  true
);
SET LOCAL search_path = pg_catalog;
SELECT pg_catalog.set_config('test.issue130_is_admin', public.is_admin()::text, true);
SELECT pg_catalog.set_config('test.issue130_has_role', public.has_role('Issue 130 Admin')::text, true);
SELECT pg_catalog.set_config(
  'test.issue130_is_club_group',
  public.is_club_group('13000000-0000-4000-8000-000000000002'::uuid)::text,
  true
);
SET LOCAL search_path = "$user", public, extensions;

SELECT is(current_setting('test.issue130_is_admin'), 'true', 'authenticated admin helper works with pg_catalog-only search_path');
SELECT is(current_setting('test.issue130_has_role'), 'true', 'authenticated role helper works with pg_catalog-only search_path');
SELECT is(current_setting('test.issue130_is_club_group'), 'true', 'authenticated club helper works with pg_catalog-only search_path');

RESET ROLE;
SELECT * FROM finish();
ROLLBACK;
