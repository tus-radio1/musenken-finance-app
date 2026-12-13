-- Issue #252: reading the ledger got slower in proportion to the rows the RLS
-- policies had to inspect.
--
-- The SELECT policies of public.transactions and public.subsidy_items called
-- public.can_read_group(accounting_group_id) once per row. That helper is
-- SECURITY DEFINER, so the planner cannot inline it: every call runs its own
-- executor (about 1-3 ms), and wrapping its inner calls in (SELECT ...) saves
-- nothing. The unwrapped is_admin() / is_accounting_or_admin() calls in the
-- same policies were also evaluated per row. subsidy_item_links is slow only
-- because its read policy runs EXISTS over those two tables and re-enters
-- their per-row policies.
--
-- Fix: add public.readable_group_ids(), the set form of can_read_group, and
-- compare against it through an InitPlan,
--   accounting_group_id = ANY ((SELECT public.readable_group_ids())::uuid[]),
-- so it runs once per statement. The row-independent helpers are wrapped in
-- (SELECT ...) for the same reason. The ::uuid[] cast is required: without it
-- ANY ((SELECT ...)) parses as an ANY-subquery and does not compile.
--
-- Semantics are unchanged. Each rewritten policy keeps its name, command, roles
-- and PERMISSIVE / RESTRICTIVE kind; the only substitutions are
--   can_read_group(accounting_group_id)  -> accounting_group_id = ANY (...)
--   is_admin()                           -> (SELECT is_admin())
--   is_accounting_or_admin()             -> (SELECT is_accounting_or_admin())
-- can_read_group itself and every other policy stay as they are.
-- supabase/tests/database/ledger_read_rls.test.sql enforces the parity between
-- the two helpers and compares row visibility against the previous predicates.

BEGIN;

-- Fail fast instead of queueing ledger reads behind a lock we cannot get.
SET LOCAL lock_timeout = '5s';

-- Set form of public.can_read_group(uuid): for every accounting_groups.id,
--   id = ANY(public.readable_group_ids())  <=>  public.can_read_group(id).
-- Policies compare against it through an InitPlan, so it runs once per
-- statement instead of once per row. Change both functions together;
-- supabase/tests/database/ledger_read_rls.test.sql enforces the parity.
CREATE OR REPLACE FUNCTION public.readable_group_ids()
RETURNS uuid[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
  SELECT COALESCE(array_agg(g.id), ARRAY[]::uuid[])
  FROM public.accounting_groups AS g
  WHERE (SELECT public.is_active_member())
    AND CASE
      WHEN (SELECT public.is_officer_reader()) THEN true
      WHEN g.type = 'club' THEN false
      WHEN g.type = 'general' OR g.type IS NULL THEN true
      ELSE EXISTS (
        SELECT 1
        FROM public.user_roles AS ur
        JOIN public.roles AS r ON r.id = ur.role_id
        WHERE ur.user_id = (SELECT auth.uid())
          AND r.accounting_group_id = g.id
      )
    END;
$function$;
ALTER FUNCTION public.readable_group_ids() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.readable_group_ids() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.readable_group_ids() TO authenticated;
COMMENT ON FUNCTION public.readable_group_ids() IS
  'Set form of can_read_group(uuid); keep both in sync (ledger_read_rls.test.sql).';
COMMENT ON FUNCTION public.can_read_group(uuid) IS
  'Per-group read check; readable_group_ids() is its set form used by the ledger RLS policies. Keep both in sync (ledger_read_rls.test.sql).';

DROP POLICY IF EXISTS transactions_admin_all ON public.transactions;
CREATE POLICY transactions_admin_all ON public.transactions
  FOR ALL TO authenticated USING ((SELECT public.is_admin()));

DROP POLICY IF EXISTS transactions_select_non_deleted ON public.transactions;
CREATE POLICY transactions_select_non_deleted ON public.transactions
  FOR SELECT TO authenticated
  USING (deleted_at IS NULL AND (
    created_by = (SELECT auth.uid())
    OR accounting_group_id = ANY ((SELECT public.readable_group_ids())::uuid[])
  ));

DROP POLICY IF EXISTS visibility_transactions_select ON public.transactions;
CREATE POLICY visibility_transactions_select ON public.transactions
  AS RESTRICTIVE FOR SELECT TO authenticated
  USING (CASE WHEN (SELECT public.is_tier7()) THEN
    deleted_at IS NULL AND created_by = (SELECT auth.uid())
  ELSE (SELECT public.is_active_member()) AND (
    (SELECT public.is_admin()) OR (deleted_at IS NULL AND (
      created_by = (SELECT auth.uid())
      OR accounting_group_id = ANY ((SELECT public.readable_group_ids())::uuid[])
    ))
  ) END);

DROP POLICY IF EXISTS subsidy_items_admin_all ON public.subsidy_items;
CREATE POLICY subsidy_items_admin_all ON public.subsidy_items
  FOR ALL TO authenticated USING ((SELECT public.is_admin()));

DROP POLICY IF EXISTS subsidy_items_select_non_deleted ON public.subsidy_items;
CREATE POLICY subsidy_items_select_non_deleted ON public.subsidy_items
  FOR SELECT TO authenticated
  USING (deleted_at IS NULL AND (
    applicant_id = (SELECT auth.uid())
    OR accounting_group_id = ANY ((SELECT public.readable_group_ids())::uuid[])
    OR (SELECT public.is_accounting_or_admin())
  ));

DROP POLICY IF EXISTS visibility_subsidy_items_select ON public.subsidy_items;
CREATE POLICY visibility_subsidy_items_select ON public.subsidy_items
  AS RESTRICTIVE FOR SELECT TO authenticated
  USING (CASE WHEN (SELECT public.is_tier7()) THEN
    deleted_at IS NULL AND applicant_id = (SELECT auth.uid())
  ELSE (SELECT public.is_active_member()) AND (
    (SELECT public.is_admin()) OR (deleted_at IS NULL AND (
      applicant_id = (SELECT auth.uid())
      OR accounting_group_id = ANY ((SELECT public.readable_group_ids())::uuid[])
      OR (SELECT public.is_accounting_or_admin())
    ))
  ) END);

COMMIT;
