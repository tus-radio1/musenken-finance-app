ALTER TABLE public.audit_logs
  ADD COLUMN source text NOT NULL DEFAULT 'legacy'
    CHECK (source IN ('legacy', 'db_trigger', 'db_rpc')),
  ADD COLUMN actor_kind text NOT NULL DEFAULT 'unknown'
    CHECK (actor_kind IN ('user', 'service', 'system', 'unknown')),
  ADD COLUMN operation_id uuid;

DROP POLICY IF EXISTS audit_logs_insert_own ON public.audit_logs;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE
  ON TABLE public.audit_logs FROM PUBLIC, anon, authenticated, service_role;

DO $column_grants$
DECLARE
  grant_row record;
  grantee_sql text;
BEGIN
  FOR grant_row IN
    SELECT a.attname, x.privilege_type, x.grantee
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    JOIN pg_catalog.pg_attribute a ON a.attrelid = c.oid
    CROSS JOIN LATERAL pg_catalog.aclexplode(a.attacl) AS x
    WHERE n.nspname = 'public'
      AND c.relname = 'audit_logs'
      AND a.attnum > 0
      AND NOT a.attisdropped
      AND x.privilege_type IN ('INSERT', 'UPDATE')
      AND (
        x.grantee = 0
        OR pg_catalog.pg_get_userbyid(x.grantee) IN ('anon', 'authenticated', 'service_role')
      )
  LOOP
    grantee_sql := CASE
      WHEN grant_row.grantee = 0 THEN 'PUBLIC'
      ELSE pg_catalog.quote_ident(pg_catalog.pg_get_userbyid(grant_row.grantee))
    END;
    EXECUTE pg_catalog.format(
      'REVOKE %s (%I) ON TABLE public.audit_logs FROM %s',
      grant_row.privilege_type,
      grant_row.attname,
      grantee_sql
    );
  END LOOP;
END;
$column_grants$;

CREATE SCHEMA IF NOT EXISTS private AUTHORIZATION postgres;
ALTER SCHEMA private OWNER TO postgres;
REVOKE ALL ON SCHEMA private FROM PUBLIC, anon, authenticated, service_role;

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
  v_changed_columns jsonb;
  v_action text;
  v_record_id uuid;
  v_actor uuid;
  v_actor_kind text;
BEGIN
  IF TG_TABLE_SCHEMA <> 'public'
     OR TG_TABLE_NAME NOT IN ('transactions', 'subsidy_items', 'budgets', 'user_roles', 'profiles') THEN
    RAISE EXCEPTION 'Unsupported audit trigger attachment';
  END IF;

  IF auth.role() = 'service_role' THEN
    v_actor := NULL;
    v_actor_kind := 'service';
  ELSIF auth.uid() IS NOT NULL THEN
    v_actor := auth.uid();
    v_actor_kind := 'user';
  ELSE
    v_actor := NULL;
    v_actor_kind := 'unknown';
  END IF;

  IF TG_OP = 'INSERT' THEN
    v_new := pg_catalog.to_jsonb(NEW);
    v_old_snapshot := NULL;
    v_new_snapshot := v_new;
    v_action := 'INSERT';
    v_record_id := (v_new ->> 'id')::uuid;
  ELSIF TG_OP = 'DELETE' THEN
    v_old := pg_catalog.to_jsonb(OLD);
    v_old_snapshot := v_old;
    v_new_snapshot := NULL;
    v_action := 'DELETE';
    v_record_id := (v_old ->> 'id')::uuid;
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
    v_record_id := (v_new ->> 'id')::uuid;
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
    source, actor_kind, operation_id
  ) VALUES (
    TG_TABLE_NAME, v_record_id, v_action, v_old_snapshot, v_new_snapshot, v_actor,
    'db_trigger', v_actor_kind, NULL
  );

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$function$;
ALTER FUNCTION private.audit_row_change() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.audit_row_change() FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.create_transfer(
  p_date date,
  p_amount integer,
  p_from_account_id uuid,
  p_to_account_id uuid,
  p_description text,
  p_receipt_url text DEFAULT NULL,
  p_remarks text DEFAULT NULL,
  p_created_by uuid DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_transfer_id uuid := pg_catalog.gen_random_uuid();
  v_club_group_id uuid;
  v_fiscal_year_id integer;
  v_created_by uuid := COALESCE(auth.uid(), p_created_by);
BEGIN
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'Password change required' USING ERRCODE = '42501';
  END IF;

  IF auth.uid() IS NOT NULL AND NOT public.is_accounting_or_admin() THEN
    RAISE EXCEPTION 'Insufficient privileges to create a transfer';
  END IF;
  IF p_from_account_id = p_to_account_id THEN
    RAISE EXCEPTION 'Source and destination accounts must be different';
  END IF;
  IF p_amount <= 0 THEN
    RAISE EXCEPTION 'Transfer amount must be positive';
  END IF;

  SELECT id INTO v_club_group_id
  FROM public.accounting_groups
  WHERE type = 'club'
  LIMIT 1;
  IF v_club_group_id IS NULL THEN
    RAISE EXCEPTION 'Club-wide accounting group not found';
  END IF;

  SELECT year INTO v_fiscal_year_id
  FROM public.fiscal_years
  WHERE start_date <= p_date AND end_date >= p_date
  LIMIT 1;

  INSERT INTO public.transactions (
    id, date, amount, description, accounting_group_id,
    fiscal_year_id, financial_account_id, transaction_kind, transfer_id,
    receipt_url, remarks, created_by, approval_status, approved_by, approved_at
  ) VALUES (
    pg_catalog.gen_random_uuid(), p_date, -p_amount, p_description, v_club_group_id,
    v_fiscal_year_id, p_from_account_id, 'transfer', v_transfer_id,
    p_receipt_url, p_remarks, v_created_by, 'approved', v_created_by, now()
  ), (
    pg_catalog.gen_random_uuid(), p_date, p_amount, p_description, v_club_group_id,
    v_fiscal_year_id, p_to_account_id, 'transfer', v_transfer_id,
    p_receipt_url, p_remarks, v_created_by, 'approved', v_created_by, now()
  );

  RETURN v_transfer_id;
END;
$function$;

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
      WHERE table_name = 'profiles' AND record_id = p_user_id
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

DROP TRIGGER IF EXISTS audit_deleted_transaction ON public.transactions;
DROP TRIGGER IF EXISTS audit_deleted_subsidy_item ON public.subsidy_items;
DROP FUNCTION public.audit_deleted_receipt_record();

CREATE TRIGGER audit_row_change
AFTER INSERT OR UPDATE OR DELETE ON public.transactions
FOR EACH ROW EXECUTE FUNCTION private.audit_row_change();
CREATE TRIGGER audit_row_change
AFTER INSERT OR UPDATE OR DELETE ON public.subsidy_items
FOR EACH ROW EXECUTE FUNCTION private.audit_row_change();
CREATE TRIGGER audit_row_change
AFTER INSERT OR UPDATE OR DELETE ON public.budgets
FOR EACH ROW EXECUTE FUNCTION private.audit_row_change();
CREATE TRIGGER audit_row_change
AFTER INSERT OR UPDATE OR DELETE ON public.user_roles
FOR EACH ROW EXECUTE FUNCTION private.audit_row_change();
CREATE TRIGGER audit_row_change
AFTER INSERT OR UPDATE OR DELETE ON public.profiles
FOR EACH ROW EXECUTE FUNCTION private.audit_row_change();
