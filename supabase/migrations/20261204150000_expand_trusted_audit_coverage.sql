BEGIN;

ALTER TABLE public.audit_logs
  ALTER COLUMN record_id TYPE text USING record_id::text,
  ADD COLUMN actor_label text;

CREATE TABLE private.audit_system_context (
  transaction_id bigint PRIMARY KEY,
  label text NOT NULL CHECK (label = 'update-fiscal-year')
);
ALTER TABLE private.audit_system_context OWNER TO postgres;
REVOKE ALL ON TABLE private.audit_system_context FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.audit_row_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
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
       'financial_accounts', 'accounting_groups', 'fiscal_years', 'roles', 'system_config'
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
     AND TG_OP = 'UPDATE'
     AND v_actor_kind = 'user'
     AND public.is_admin()
     AND (v_old ->> 'created_by')::uuid = auth.uid()
     AND ROW(v_old -> 'approval_status', v_old -> 'approved_by', v_old -> 'approved_at', v_old -> 'rejected_reason')
       IS DISTINCT FROM ROW(v_new -> 'approval_status', v_new -> 'approved_by', v_new -> 'approved_at', v_new -> 'rejected_reason') THEN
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

CREATE OR REPLACE FUNCTION public.soft_delete_member(p_user_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_admin boolean;
  v_profile public.profiles%ROWTYPE;
  v_deleted_at timestamptz := pg_catalog.now();
BEGIN
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'Password change required' USING ERRCODE = '42501';
  END IF;
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  IF p_user_id = v_actor THEN
    RAISE EXCEPTION 'Cannot delete yourself' USING ERRCODE = '42501';
  END IF;

  LOCK TABLE public.user_roles IN SHARE ROW EXCLUSIVE MODE;
  LOCK TABLE public.roles IN SHARE MODE;
  v_admin := public.is_admin();
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = v_actor AND deleted_at IS NULL)
     OR NOT (v_admin OR public.has_role('会計') OR public.has_role('部長') OR public.has_role('副部長')) THEN
    RAISE EXCEPTION 'Member management permission required' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_profile FROM public.profiles WHERE id = p_user_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Member not found' USING ERRCODE = 'P0002';
  END IF;
  IF NOT v_admin AND EXISTS (
    SELECT 1 FROM public.user_roles ur JOIN public.roles r ON r.id = ur.role_id
    WHERE ur.user_id = p_user_id AND (
      r.type IS DISTINCT FROM 'general' OR r.accounting_group_id IS NOT NULL
      OR r.name IN ('会計', '部長', '副部長')
    )
  ) THEN
    RAISE EXCEPTION 'Protected member requires admin' USING ERRCODE = '42501';
  END IF;
  IF v_profile.deleted_at IS NOT NULL THEN
    IF NOT v_admin AND NOT EXISTS (
      SELECT 1 FROM public.audit_logs
      WHERE table_name = 'profiles' AND record_id = p_user_id::text
        AND action = 'SOFT_DELETE' AND changed_by = v_actor
        AND source = 'db_trigger'
        AND new_data ->> 'deleted_at' = (pg_catalog.to_jsonb(v_profile.deleted_at) #>> '{}')
    ) THEN
      RAISE EXCEPTION 'Deleted member retry requires original operator or admin' USING ERRCODE = '42501';
    END IF;
    RETURN p_user_id;
  END IF;

  DELETE FROM public.user_roles WHERE user_id = p_user_id;
  UPDATE public.profiles SET deleted_at = v_deleted_at, updated_at = v_deleted_at
  WHERE id = p_user_id AND deleted_at IS NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Member was not updated' USING ERRCODE = 'P0002';
  END IF;
  RETURN p_user_id;
END;
$function$;

CREATE TRIGGER audit_row_change
AFTER INSERT OR UPDATE OR DELETE ON public.financial_accounts
FOR EACH ROW EXECUTE FUNCTION private.audit_row_change();
CREATE TRIGGER audit_row_change
AFTER INSERT OR UPDATE OR DELETE ON public.accounting_groups
FOR EACH ROW EXECUTE FUNCTION private.audit_row_change();
CREATE TRIGGER audit_row_change
AFTER INSERT OR UPDATE OR DELETE ON public.fiscal_years
FOR EACH ROW EXECUTE FUNCTION private.audit_row_change();
CREATE TRIGGER audit_row_change
AFTER INSERT OR UPDATE OR DELETE ON public.roles
FOR EACH ROW EXECUTE FUNCTION private.audit_row_change();
CREATE TRIGGER audit_row_change
AFTER INSERT OR UPDATE OR DELETE ON public.system_config
FOR EACH ROW EXECUTE FUNCTION private.audit_row_change();

CREATE FUNCTION private.set_current_fiscal_year(p_year integer)
RETURNS boolean
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  IF current_user <> 'postgres' OR session_user <> 'postgres'
     OR auth.role() IS NOT NULL OR auth.uid() IS NOT NULL THEN
    RAISE EXCEPTION 'Database scheduler identity required' USING ERRCODE = '42501';
  END IF;
  IF p_year IS NULL THEN
    RAISE EXCEPTION 'Fiscal year is required' USING ERRCODE = '22023';
  END IF;

  LOCK TABLE public.fiscal_years IN SHARE ROW EXCLUSIVE MODE;
  IF NOT EXISTS (SELECT 1 FROM public.fiscal_years WHERE year = p_year) THEN
    RAISE EXCEPTION 'Fiscal year % does not exist', p_year USING ERRCODE = 'P0002';
  END IF;

  INSERT INTO private.audit_system_context (transaction_id, label)
  VALUES (pg_catalog.txid_current(), 'update-fiscal-year');

  UPDATE public.fiscal_years SET is_current = false WHERE is_current IS TRUE;
  UPDATE public.fiscal_years SET is_current = true WHERE year = p_year;

  DELETE FROM private.audit_system_context
  WHERE transaction_id = pg_catalog.txid_current();
  RETURN true;
END;
$$;

CREATE FUNCTION private.rollover_fiscal_year()
RETURNS boolean
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT private.set_current_fiscal_year(
    EXTRACT(YEAR FROM
      ((pg_catalog.statement_timestamp() AT TIME ZONE 'Asia/Tokyo')
       - INTERVAL '3 months'))::integer
  );
$$;

ALTER FUNCTION private.set_current_fiscal_year(integer) OWNER TO postgres;
ALTER FUNCTION private.rollover_fiscal_year() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.set_current_fiscal_year(integer),
  private.rollover_fiscal_year() FROM PUBLIC, anon, authenticated, service_role;

REVOKE TRUNCATE ON TABLE
  public.transactions,
  public.subsidy_items,
  public.budgets,
  public.user_roles,
  public.profiles,
  public.financial_accounts,
  public.accounting_groups,
  public.fiscal_years,
  public.roles,
  public.system_config
FROM PUBLIC, anon, authenticated, service_role;

COMMIT;
