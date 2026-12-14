-- Issue #79: wrap every row-independent function call in the public RLS
-- policies in (SELECT ...) so Postgres evaluates it once per statement (an
-- InitPlan) instead of once per row.
--
-- Supabase's Performance Advisor flags unwrapped auth.uid() calls
-- (auth_rls_initplan). The same applies to the helpers that depend only on the
-- caller, not on the row being checked:
--   auth.uid()                     -> (SELECT auth.uid())
--   public.is_admin()              -> (SELECT public.is_admin())
--   public.is_accounting_or_admin()-> (SELECT public.is_accounting_or_admin())
--   public.is_active_member()      -> (SELECT public.is_active_member())
--   public.is_tier7()              -> (SELECT public.is_tier7())
--   public.has_role('会計')        -> (SELECT public.has_role('会計'))
-- Row-dependent calls such as public.is_club_group(accounting_group_id) stay
-- as they are, and sub-expressions that were already wrapped are untouched.
-- Policies with nothing left to wrap (the SELECT policies rewritten in
-- 20261215100000, the password-change gates, storage.objects) are not listed.
--
-- Semantics are unchanged. ALTER POLICY is used instead of DROP / CREATE, so
-- each policy keeps its name, command, roles and PERMISSIVE / RESTRICTIVE kind;
-- only the USING / WITH CHECK expression text changes, and a policy with no
-- WITH CHECK (an ALL policy that falls back to USING) keeps none.
-- supabase/tests/database/rls_initplan.test.sql guards against an unwrapped
-- call coming back.

BEGIN;

-- Replacing a policy takes a short lock on its table; fail fast rather than
-- queue behind a long transaction and block every query on the table.
SET LOCAL lock_timeout = '5s';

-- accounting_groups
ALTER POLICY accounting_groups_admin_all ON public.accounting_groups
  USING ((select public.is_admin()));

ALTER POLICY accounting_groups_insert_admin_accounting ON public.accounting_groups
  WITH CHECK ((select public.is_accounting_or_admin()));

ALTER POLICY accounting_groups_update_admin_accounting ON public.accounting_groups
  USING ((select public.is_accounting_or_admin()))
  WITH CHECK ((select public.is_accounting_or_admin()));

ALTER POLICY visibility_accounting_groups_delete ON public.accounting_groups
  USING ((select public.is_active_member()));

ALTER POLICY visibility_accounting_groups_insert ON public.accounting_groups
  WITH CHECK ((select public.is_active_member()));

ALTER POLICY visibility_accounting_groups_update ON public.accounting_groups
  USING ((select public.is_active_member()))
  WITH CHECK ((select public.is_active_member()));

-- audit_logs
ALTER POLICY audit_logs_select_accounting ON public.audit_logs
  USING ((select public.is_accounting_or_admin()));

ALTER POLICY audit_logs_select_admin ON public.audit_logs
  USING ((select public.is_admin()));

ALTER POLICY audit_logs_select_own ON public.audit_logs
  USING ((changed_by = (select auth.uid())));

ALTER POLICY visibility_audit_logs_all ON public.audit_logs
  USING ((select public.is_active_member()))
  WITH CHECK ((select public.is_active_member()));

-- budgets
ALTER POLICY visibility_budgets_delete ON public.budgets
  USING ((select public.is_active_member()));

ALTER POLICY visibility_budgets_insert ON public.budgets
  WITH CHECK ((select public.is_active_member()));

ALTER POLICY visibility_budgets_update ON public.budgets
  USING ((select public.is_active_member()))
  WITH CHECK ((select public.is_active_member()));

-- financial_accounts
ALTER POLICY financial_accounts_admin_all ON public.financial_accounts
  USING ((select public.is_admin()));

ALTER POLICY visibility_financial_accounts_all ON public.financial_accounts
  USING ((select public.is_active_member()))
  WITH CHECK ((select public.is_active_member()));

-- fiscal_years
ALTER POLICY fiscal_years_insert_admin_accounting ON public.fiscal_years
  WITH CHECK ((select public.is_accounting_or_admin()));

ALTER POLICY visibility_fiscal_years_delete ON public.fiscal_years
  USING ((select public.is_active_member()));

ALTER POLICY visibility_fiscal_years_insert ON public.fiscal_years
  WITH CHECK ((select public.is_active_member()));

ALTER POLICY visibility_fiscal_years_update ON public.fiscal_years
  USING ((select public.is_active_member()))
  WITH CHECK ((select public.is_active_member()));

-- profiles
ALTER POLICY profiles_admin_all ON public.profiles
  USING ((select public.is_admin()));

ALTER POLICY profiles_select_authenticated ON public.profiles
  USING (((id = (select auth.uid())) OR (select public.is_active_member())));

ALTER POLICY visibility_profiles_delete ON public.profiles
  USING ((select public.is_active_member()));

ALTER POLICY visibility_profiles_insert ON public.profiles
  WITH CHECK ((select public.is_active_member()));

ALTER POLICY visibility_profiles_select ON public.profiles
  USING ((((select auth.uid()) IS NOT NULL) AND ((id = (select auth.uid())) OR (select public.is_active_member()))));

ALTER POLICY visibility_profiles_update ON public.profiles
  USING ((select public.is_active_member()))
  WITH CHECK ((select public.is_active_member()));

-- roles
ALTER POLICY roles_admin_all ON public.roles
  USING ((select public.is_admin()));

ALTER POLICY visibility_roles_delete ON public.roles
  USING ((select public.is_active_member()));

ALTER POLICY visibility_roles_insert ON public.roles
  WITH CHECK ((select public.is_active_member()));

ALTER POLICY visibility_roles_select ON public.roles
  USING (
    (select public.is_active_member())
    OR EXISTS (
      SELECT 1
      FROM public.user_roles ur
      WHERE ur.user_id = (select auth.uid())
        AND ur.role_id = roles.id
    )
  );

ALTER POLICY visibility_roles_update ON public.roles
  USING ((select public.is_active_member()))
  WITH CHECK ((select public.is_active_member()));

-- subsidy_items
ALTER POLICY subsidy_items_delete_own_pending ON public.subsidy_items
  USING (((applicant_id = (select auth.uid())) AND (status = 'pending'::subsidy_status) AND (deleted_at IS NULL)));

ALTER POLICY subsidy_items_insert_own ON public.subsidy_items
  WITH CHECK ((applicant_id = (select auth.uid())));

ALTER POLICY subsidy_items_update_admin_accounting ON public.subsidy_items
  USING (((deleted_at IS NULL) AND ((select public.is_admin()) OR (select public.has_role('会計')))));

ALTER POLICY subsidy_items_update_own ON public.subsidy_items
  USING (((applicant_id = (select auth.uid())) AND (status = ANY (ARRAY['pending'::subsidy_status, 'approved'::subsidy_status])) AND (deleted_at IS NULL)))
  WITH CHECK (((applicant_id = (select auth.uid())) AND (status = ANY (ARRAY['pending'::subsidy_status, 'approved'::subsidy_status])) AND (deleted_at IS NULL)));

ALTER POLICY tier7_subsidy_items_delete ON public.subsidy_items
  USING ((select public.is_active_member()));

ALTER POLICY tier7_subsidy_items_insert ON public.subsidy_items
  WITH CHECK ((select public.is_active_member()));

ALTER POLICY tier7_subsidy_items_update ON public.subsidy_items
  USING ((select public.is_active_member()))
  WITH CHECK ((select public.is_active_member()));

-- system_config
ALTER POLICY system_config_admin_all ON public.system_config
  USING ((select public.is_admin()));

ALTER POLICY visibility_system_config_delete ON public.system_config
  USING ((select public.is_active_member()));

ALTER POLICY visibility_system_config_insert ON public.system_config
  WITH CHECK ((select public.is_active_member()));

ALTER POLICY visibility_system_config_update ON public.system_config
  USING ((select public.is_active_member()))
  WITH CHECK ((select public.is_active_member()));

-- transactions
ALTER POLICY tier7_transactions_delete ON public.transactions
  USING ((select public.is_active_member()));

ALTER POLICY tier7_transactions_insert ON public.transactions
  WITH CHECK ((select public.is_active_member()));

ALTER POLICY tier7_transactions_update ON public.transactions
  USING ((select public.is_active_member()))
  WITH CHECK ((select public.is_active_member()));

ALTER POLICY transactions_delete_admin_accounting ON public.transactions
  USING ((select public.is_accounting_or_admin()));

ALTER POLICY transactions_delete_club_writers_only ON public.transactions
  USING (((NOT public.is_club_group(accounting_group_id)) OR (select public.is_admin()) OR (select public.has_role('会計'))));

ALTER POLICY transactions_delete_own_pending ON public.transactions
  USING (((created_by = (select auth.uid())) AND (approval_status = 'pending'::approval_status) AND (deleted_at IS NULL)));

ALTER POLICY transactions_update_admin_accounting ON public.transactions
  USING (((deleted_at IS NULL) AND ((select public.is_admin()) OR (select public.has_role('会計')))));

ALTER POLICY transactions_update_club_writers_only ON public.transactions
  USING (((NOT public.is_club_group(accounting_group_id)) OR (select public.is_admin()) OR (select public.has_role('会計'))))
  WITH CHECK (((NOT public.is_club_group(accounting_group_id)) OR (select public.is_admin()) OR (select public.has_role('会計'))));

ALTER POLICY transactions_update_own ON public.transactions
  USING (((created_by = (select auth.uid())) AND (approval_status = 'pending'::approval_status) AND (deleted_at IS NULL)))
  WITH CHECK ((deleted_at IS NULL));

-- user_roles
ALTER POLICY user_roles_admin_all ON public.user_roles
  USING ((select public.is_admin()));

ALTER POLICY user_roles_select_authenticated ON public.user_roles
  USING (((user_id = (select auth.uid())) OR (select public.is_active_member())));

ALTER POLICY visibility_user_roles_delete ON public.user_roles
  USING ((select public.is_active_member()));

ALTER POLICY visibility_user_roles_insert ON public.user_roles
  WITH CHECK ((select public.is_active_member()));

ALTER POLICY visibility_user_roles_select ON public.user_roles
  USING ((((select auth.uid()) IS NOT NULL) AND ((user_id = (select auth.uid())) OR (select public.is_active_member()))));

ALTER POLICY visibility_user_roles_update ON public.user_roles
  USING ((select public.is_active_member()))
  WITH CHECK ((select public.is_active_member()));

COMMIT;
