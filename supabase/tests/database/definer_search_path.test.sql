BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT plan(7);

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

INSERT INTO auth.users (id, email)
VALUES ('13000000-0000-4000-8000-000000000001', 'issue130-admin@example.test');
INSERT INTO public.profiles (id, name, student_number, grade)
VALUES ('13000000-0000-4000-8000-000000000001', 'Issue 130 Admin', '9913001', 1);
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
