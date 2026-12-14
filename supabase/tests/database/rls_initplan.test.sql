-- pgTAP: Issue #79. Every row-independent function call in an RLS policy is
-- wrapped in (SELECT ...), so Postgres evaluates it once per statement (an
-- InitPlan) instead of once per row. This file is a regression guard:
--   1. The detector used below flags unwrapped calls and ignores wrapped ones
--      and row-dependent ones (positive and negative controls).
--   2. No policy in schema public or storage contains an unwrapped call of
--      auth.uid() / auth.jwt() / auth.role() / auth.email() / current_setting()
--      or of the helpers is_admin(), is_accounting_or_admin(),
--      is_active_member(), is_tier7(), has_role().
--   3. The migration only edits expressions: representative policies keep their
--      command, PERMISSIVE / RESTRICTIVE kind and roles, and a policy without a
--      WITH CHECK (or without a USING) still has none.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT plan(17);

-- pg_get_expr prints a wrapped call as `( SELECT f(args) AS f)`. Strip those
-- first, then look for a call that is still bare. Row-dependent calls such as
-- is_club_group(accounting_group_id) are deliberately not in the list.
CREATE FUNCTION pg_temp.has_unwrapped_call(expr text) RETURNS boolean
LANGUAGE sql IMMUTABLE AS $$
  SELECT regexp_replace(
           coalesce(expr, ''),
           '\(\s*SELECT\s+[\w.]+\((?:[^()]|\([^()]*\))*\)\s+AS\s+\w+\)',
           '', 'gi'
         ) ~* '(^|[^\w.])((auth\.(uid|jwt|role|email)|(public\.)?(is_admin|is_accounting_or_admin|is_active_member|is_tier7))\(\)|current_setting\(|(public\.)?has_role\()'
$$;

-- 1. Detector controls.
SELECT ok(
  pg_temp.has_unwrapped_call('(changed_by = auth.uid())'),
  'detector flags a bare auth.uid()'
);
SELECT ok(
  pg_temp.has_unwrapped_call($$(is_admin() OR has_role('会計'::text))$$),
  'detector flags bare helper and has_role calls'
);
SELECT ok(
  pg_temp.has_unwrapped_call('(( SELECT is_active_member() AS is_active_member) AND is_admin())'),
  'detector flags a bare call next to a wrapped one'
);
SELECT ok(
  NOT pg_temp.has_unwrapped_call(
    $$((NOT is_club_group(accounting_group_id)) OR ( SELECT is_admin() AS is_admin) OR ( SELECT has_role('会計'::text) AS has_role) OR (created_by = ( SELECT auth.uid() AS uid)))$$
  ),
  'detector ignores wrapped calls and row-dependent calls'
);
SELECT ok(
  NOT pg_temp.has_unwrapped_call(NULL),
  'detector accepts a missing expression'
);

-- 2. The guard itself. The diagnostic lists the offending policies.
SELECT is(
  ARRAY(
    SELECT schemaname || '.' || tablename || '.' || policyname
    FROM pg_policies
    WHERE schemaname IN ('public', 'storage')
      AND (pg_temp.has_unwrapped_call(qual) OR pg_temp.has_unwrapped_call(with_check))
    ORDER BY 1
  ),
  ARRAY[]::text[],
  'no policy in public or storage calls a row-independent function without (SELECT ...)'
);

-- 3. Command, kind and roles are unchanged on representative policies.
SELECT is(
  (SELECT cmd || '/' || permissive || '/' || roles::text FROM pg_policies
   WHERE schemaname = 'public' AND tablename = 'accounting_groups' AND policyname = 'accounting_groups_admin_all'),
  'ALL/PERMISSIVE/{authenticated}',
  'accounting_groups_admin_all keeps ALL / PERMISSIVE / authenticated'
);
SELECT is(
  (SELECT cmd || '/' || permissive || '/' || roles::text FROM pg_policies
   WHERE schemaname = 'public' AND tablename = 'accounting_groups' AND policyname = 'visibility_accounting_groups_insert'),
  'INSERT/RESTRICTIVE/{authenticated}',
  'visibility_accounting_groups_insert keeps INSERT / RESTRICTIVE / authenticated'
);
SELECT is(
  (SELECT cmd || '/' || permissive || '/' || roles::text FROM pg_policies
   WHERE schemaname = 'public' AND tablename = 'audit_logs' AND policyname = 'audit_logs_select_own'),
  'SELECT/PERMISSIVE/{authenticated}',
  'audit_logs_select_own keeps SELECT / PERMISSIVE / authenticated'
);
SELECT is(
  (SELECT cmd || '/' || permissive || '/' || roles::text FROM pg_policies
   WHERE schemaname = 'public' AND tablename = 'subsidy_items' AND policyname = 'subsidy_items_update_own'),
  'UPDATE/PERMISSIVE/{authenticated}',
  'subsidy_items_update_own keeps UPDATE / PERMISSIVE / authenticated'
);
SELECT is(
  (SELECT cmd || '/' || permissive || '/' || roles::text FROM pg_policies
   WHERE schemaname = 'public' AND tablename = 'transactions' AND policyname = 'transactions_delete_club_writers_only'),
  'DELETE/RESTRICTIVE/{authenticated}',
  'transactions_delete_club_writers_only keeps DELETE / RESTRICTIVE / authenticated'
);
SELECT is(
  (SELECT cmd || '/' || permissive || '/' || roles::text FROM pg_policies
   WHERE schemaname = 'public' AND tablename = 'transactions' AND policyname = 'transactions_update_club_writers_only'),
  'UPDATE/RESTRICTIVE/{authenticated}',
  'transactions_update_club_writers_only keeps UPDATE / RESTRICTIVE / authenticated'
);
SELECT is(
  (SELECT cmd || '/' || permissive || '/' || roles::text FROM pg_policies
   WHERE schemaname = 'public' AND tablename = 'user_roles' AND policyname = 'visibility_user_roles_select'),
  'SELECT/RESTRICTIVE/{authenticated}',
  'visibility_user_roles_select keeps SELECT / RESTRICTIVE / authenticated'
);

-- An ALL policy with no WITH CHECK falls back to USING; it must stay that way,
-- and INSERT / SELECT policies keep only the clause that applies to them.
SELECT is(
  (SELECT with_check FROM pg_policies
   WHERE schemaname = 'public' AND tablename = 'profiles' AND policyname = 'profiles_admin_all'),
  NULL,
  'profiles_admin_all (ALL) still has no WITH CHECK'
);
SELECT is(
  (SELECT qual FROM pg_policies
   WHERE schemaname = 'public' AND tablename = 'subsidy_items' AND policyname = 'subsidy_items_insert_own'),
  NULL,
  'subsidy_items_insert_own (INSERT) still has no USING'
);
SELECT is(
  (SELECT with_check FROM pg_policies
   WHERE schemaname = 'public' AND tablename = 'audit_logs' AND policyname = 'audit_logs_select_own'),
  NULL,
  'audit_logs_select_own (SELECT) still has no WITH CHECK'
);

-- The rewritten expression is a real InitPlan wrapper, not a dropped check.
SELECT matches(
  (SELECT qual FROM pg_policies
   WHERE schemaname = 'public' AND tablename = 'transactions' AND policyname = 'transactions_update_own'),
  '\( SELECT auth\.uid\(\) AS uid\)',
  'transactions_update_own wraps auth.uid() in a sub-select'
);

SELECT * FROM finish();
ROLLBACK;
