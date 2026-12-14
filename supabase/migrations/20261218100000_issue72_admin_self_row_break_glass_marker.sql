-- Issue #72: make admin self-row approval changes (break-glass) reviewable.
--
-- Policy (decided 2026-12-14): a global admin keeps the break-glass path, i.e.
-- may change approval fields on their own transaction from the edit form.
-- Instead of forbidding it, private.audit_row_change() flags every such change
-- with new_data.break_glass = 'admin_self_row_correction' so the 変更履歴
-- screen can filter and highlight them for review by other admins / 会計.
--
-- This migration replaces only the marker condition of the trigger function.
-- The marker now also covers:
--   (A) UPDATE of an approval field on a row the admin owns before OR after the
--       change (an admin reassigning a row to themselves while deciding it);
--   (B) UPDATE that takes over a row which already carries a decision;
--   (C) INSERT of an own row that does not start as a fresh pending application
--       (Data API bypass of createTransaction; transfers are excluded).
-- No schema change, no data rewrite, no trigger change; safe to deploy before
-- or after the app. Rows written before this migration keep the old marker rule
-- (audit_logs is append-only; no backfill).
--
-- This also supersedes the comment in guard_transactions_write()
-- (20261206140000) that says the break-glass audit is enforced by the app: the
-- audit trigger records it. The guard itself is unchanged.
--
-- Rollback: roll forward by re-running the private.audit_row_change() body from
-- 20261208100000_subsidy_pr4_link_foundation.sql.

CREATE OR REPLACE FUNCTION private.audit_row_change()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_old jsonb;
  v_new jsonb;
  v_old_snapshot jsonb;
  v_new_snapshot jsonb;
  v_key_name text;
  v_record_id text;
  v_changed_columns jsonb;
  v_action text;
  v_actor uuid;
  v_actor_kind text;
  v_actor_label text;
BEGIN
  IF TG_TABLE_SCHEMA <> 'public'
     OR TG_TABLE_NAME NOT IN (
       'transactions', 'subsidy_items', 'budgets', 'user_roles', 'profiles',
       'financial_accounts', 'accounting_groups', 'fiscal_years', 'roles', 'system_config',
       'subsidy_item_links'
     ) THEN
    RAISE EXCEPTION 'Unsupported audit trigger attachment';
  END IF;

  v_key_name := CASE TG_TABLE_NAME
    WHEN 'fiscal_years' THEN 'year'
    WHEN 'system_config' THEN 'key'
    ELSE 'id'
  END;

  IF TG_OP = 'INSERT' THEN
    v_new := pg_catalog.to_jsonb(NEW);
    v_old_snapshot := NULL;
    v_new_snapshot := v_new;
    v_action := 'INSERT';
    v_record_id := v_new ->> v_key_name;
  ELSIF TG_OP = 'DELETE' THEN
    v_old := pg_catalog.to_jsonb(OLD);
    v_old_snapshot := v_old;
    v_new_snapshot := NULL;
    v_action := 'DELETE';
    v_record_id := v_old ->> v_key_name;
  ELSE
    v_old := pg_catalog.to_jsonb(OLD);
    v_new := pg_catalog.to_jsonb(NEW);
    IF (v_old - 'updated_at') = (v_new - 'updated_at') THEN
      RETURN NEW;
    END IF;
    IF v_old ->> 'deleted_at' IS NULL AND v_new ->> 'deleted_at' IS NOT NULL THEN
      v_action := 'SOFT_DELETE';
    ELSE
      v_action := 'UPDATE';
    END IF;
    v_old_snapshot := v_old;
    v_new_snapshot := v_new;
    v_record_id := v_new ->> v_key_name;
  END IF;

  IF v_record_id IS NULL THEN
    RAISE EXCEPTION 'Audit key % is missing for %.%', v_key_name, TG_TABLE_SCHEMA, TG_TABLE_NAME;
  END IF;

  IF TG_TABLE_NAME = 'fiscal_years'
     AND session_user = 'postgres'
     AND auth.role() IS NULL AND auth.uid() IS NULL
     AND EXISTS (
       SELECT 1
       FROM private.audit_system_context AS context
       WHERE context.transaction_id = pg_catalog.txid_current()
         AND context.label = 'update-fiscal-year'
     ) THEN
    v_actor := NULL;
    v_actor_kind := 'system';
    v_actor_label := 'update-fiscal-year';
  ELSIF auth.role() = 'service_role' THEN
    v_actor := NULL;
    v_actor_kind := 'service';
    v_actor_label := NULL;
  ELSIF auth.uid() IS NOT NULL THEN
    v_actor := auth.uid();
    v_actor_kind := 'user';
    v_actor_label := NULL;
  ELSE
    v_actor := NULL;
    v_actor_kind := 'unknown';
    v_actor_label := NULL;
  END IF;

  IF TG_TABLE_NAME = 'profiles' THEN
    IF TG_OP = 'INSERT' THEN
      SELECT COALESCE(pg_catalog.jsonb_agg(column_name ORDER BY column_name), '[]'::jsonb)
      INTO v_changed_columns
      FROM pg_catalog.jsonb_object_keys(v_new - 'id' - 'name' - 'grade' - 'deleted_at' - 'updated_at') AS keys(column_name);
    ELSIF TG_OP = 'DELETE' THEN
      SELECT COALESCE(pg_catalog.jsonb_agg(column_name ORDER BY column_name), '[]'::jsonb)
      INTO v_changed_columns
      FROM pg_catalog.jsonb_object_keys(v_old - 'id' - 'name' - 'grade' - 'deleted_at' - 'updated_at') AS keys(column_name);
    ELSE
      SELECT COALESCE(pg_catalog.jsonb_agg(column_name ORDER BY column_name), '[]'::jsonb)
      INTO v_changed_columns
      FROM (
        SELECT candidates.column_name
        FROM (
          SELECT column_name
          FROM pg_catalog.jsonb_object_keys(v_old - 'id' - 'name' - 'grade' - 'deleted_at' - 'updated_at') AS old_keys(column_name)
          UNION
          SELECT column_name
          FROM pg_catalog.jsonb_object_keys(v_new - 'id' - 'name' - 'grade' - 'deleted_at' - 'updated_at') AS new_keys(column_name)
        ) AS candidates
        WHERE (v_old -> candidates.column_name) IS DISTINCT FROM (v_new -> candidates.column_name)
      ) AS changed;
    END IF;

    IF v_old_snapshot IS NOT NULL THEN
      v_old_snapshot := pg_catalog.jsonb_build_object(
        'id', v_old -> 'id',
        'name', v_old -> 'name',
        'grade', v_old -> 'grade',
        'deleted_at', v_old -> 'deleted_at',
        'changed_columns', v_changed_columns
      );
    END IF;
    IF v_new_snapshot IS NOT NULL THEN
      v_new_snapshot := pg_catalog.jsonb_build_object(
        'id', v_new -> 'id',
        'name', v_new -> 'name',
        'grade', v_new -> 'grade',
        'deleted_at', v_new -> 'deleted_at',
        'changed_columns', v_changed_columns
      );
    END IF;
  END IF;

  IF TG_TABLE_NAME = 'transactions'
     AND v_actor_kind = 'user'
     AND public.is_admin()
     AND (
       -- (A) approval fields changed on a row the admin owns before or after the change
       (TG_OP = 'UPDATE'
        AND auth.uid() IN ((v_old ->> 'created_by')::uuid, (v_new ->> 'created_by')::uuid)
        AND ROW(v_old -> 'approval_status', v_old -> 'approved_by', v_old -> 'approved_at', v_old -> 'rejected_reason')
          IS DISTINCT FROM ROW(v_new -> 'approval_status', v_new -> 'approved_by', v_new -> 'approved_at', v_new -> 'rejected_reason'))
       -- (B) the admin takes over a row that already carries a decision
       OR (TG_OP = 'UPDATE'
        AND (v_new ->> 'created_by')::uuid = auth.uid()
        AND (v_old ->> 'created_by') IS DISTINCT FROM (v_new ->> 'created_by')
        AND v_new ->> 'approval_status' IS DISTINCT FROM 'pending')
       -- (C) the admin inserts their own row in a decided state (Data API bypass of createTransaction)
       OR (TG_OP = 'INSERT'
        AND (v_new ->> 'created_by')::uuid = auth.uid()
        AND v_new ->> 'transaction_kind' IS DISTINCT FROM 'transfer'
        AND ROW(v_new ->> 'approval_status', v_new ->> 'approved_by', v_new ->> 'approved_at', v_new ->> 'rejected_reason')
          IS DISTINCT FROM ROW('pending'::text, NULL::text, NULL::text, NULL::text))
     ) THEN
    v_new_snapshot := pg_catalog.jsonb_set(
      v_new_snapshot,
      '{break_glass}',
      '"admin_self_row_correction"'::jsonb,
      true
    );
  END IF;

  INSERT INTO public.audit_logs (
    table_name, record_id, action, old_data, new_data, changed_by,
    source, actor_kind, actor_label, operation_id
  ) VALUES (
    TG_TABLE_NAME, v_record_id, v_action, v_old_snapshot, v_new_snapshot, v_actor,
    'db_trigger', v_actor_kind, v_actor_label, NULL
  );

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$function$;

ALTER FUNCTION private.audit_row_change() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.audit_row_change() FROM PUBLIC, anon, authenticated, service_role;
