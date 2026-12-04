BEGIN;
CREATE EXTENSION IF NOT EXISTS pg_cron SCHEMA pg_catalog;

LOCK TABLE public.fiscal_years IN SHARE ROW EXCLUSIVE MODE;
DO $$
DECLARE
  v_years text;
BEGIN
  IF (SELECT pg_catalog.count(*) FROM public.fiscal_years WHERE is_current IS TRUE) > 1 THEN
    SELECT pg_catalog.string_agg(fy.year::text, ', ' ORDER BY fy.year)
      INTO v_years
    FROM public.fiscal_years AS fy
    WHERE fy.is_current IS TRUE;
    RAISE EXCEPTION 'Multiple current fiscal years exist'
      USING ERRCODE = '23514',
            DETAIL = pg_catalog.format('Current fiscal-year values: %s', v_years),
            HINT = 'Investigate and explicitly reconcile the current flags before retrying this migration.';
  END IF;
END;
$$;

CREATE UNIQUE INDEX fiscal_years_one_current_idx
ON public.fiscal_years (is_current)
WHERE is_current IS TRUE;

CREATE OR REPLACE FUNCTION private.set_current_fiscal_year(p_year integer)
RETURNS boolean
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  v_today date;
  v_start_date date;
  v_end_date date;
  v_is_current boolean;
  v_period_count bigint;
BEGIN
  IF current_user <> 'postgres' OR session_user <> 'postgres'
     OR auth.role() IS NOT NULL OR auth.uid() IS NOT NULL THEN
    RAISE EXCEPTION 'Database scheduler identity required' USING ERRCODE = '42501';
  END IF;
  IF p_year IS NULL THEN
    RAISE EXCEPTION 'Fiscal year is required' USING ERRCODE = '22023';
  END IF;

  v_today := (pg_catalog.statement_timestamp() AT TIME ZONE 'Asia/Tokyo')::date;
  LOCK TABLE public.fiscal_years IN SHARE ROW EXCLUSIVE MODE;
  SELECT fy.start_date, fy.end_date, fy.is_current
    INTO v_start_date, v_end_date, v_is_current
  FROM public.fiscal_years AS fy
  WHERE fy.year = p_year;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Fiscal year % does not exist', p_year USING ERRCODE = 'P0002';
  END IF;
  IF v_start_date > v_today OR v_end_date < v_today THEN
    RAISE EXCEPTION 'Fiscal year % does not contain today''s JST date', p_year
      USING ERRCODE = '22023';
  END IF;

  SELECT pg_catalog.count(*) INTO v_period_count
  FROM public.fiscal_years AS fy
  WHERE fy.start_date <= v_today AND fy.end_date >= v_today;
  IF v_period_count <> 1 THEN
    RAISE EXCEPTION 'Multiple fiscal-year periods contain today''s JST date (%)', v_today
      USING ERRCODE = '22023';
  END IF;
  IF v_is_current IS TRUE THEN
    RETURN false;
  END IF;

  INSERT INTO private.audit_system_context (transaction_id, label)
  VALUES (pg_catalog.txid_current(), 'update-fiscal-year');
  UPDATE public.fiscal_years SET is_current = false WHERE is_current IS TRUE;
  UPDATE public.fiscal_years SET is_current = true WHERE year = p_year;
  DELETE FROM private.audit_system_context
  WHERE transaction_id = pg_catalog.txid_current();
  RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION private.rollover_fiscal_year()
RETURNS boolean
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  v_today date;
  v_period_count bigint;
  v_target_year integer;
BEGIN
  IF current_user <> 'postgres' OR session_user <> 'postgres'
     OR auth.role() IS NOT NULL OR auth.uid() IS NOT NULL THEN
    RAISE EXCEPTION 'Database scheduler identity required' USING ERRCODE = '42501';
  END IF;

  v_today := (pg_catalog.statement_timestamp() AT TIME ZONE 'Asia/Tokyo')::date;
  LOCK TABLE public.fiscal_years IN SHARE ROW EXCLUSIVE MODE;
  SELECT pg_catalog.count(*) INTO v_period_count
  FROM public.fiscal_years AS fy
  WHERE fy.start_date <= v_today AND fy.end_date >= v_today;
  IF v_period_count = 0 THEN
    RAISE NOTICE 'No fiscal year contains JST date %', v_today;
    RETURN false;
  END IF;
  IF v_period_count > 1 THEN
    RAISE EXCEPTION 'Multiple fiscal-year periods contain today''s JST date (%)', v_today
      USING ERRCODE = '22023';
  END IF;

  SELECT fy.year INTO v_target_year
  FROM public.fiscal_years AS fy
  WHERE fy.start_date <= v_today AND fy.end_date >= v_today;
  RETURN private.set_current_fiscal_year(v_target_year);
END;
$function$;

ALTER FUNCTION private.set_current_fiscal_year(integer) OWNER TO postgres;
ALTER FUNCTION private.rollover_fiscal_year() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.set_current_fiscal_year(integer),
  private.rollover_fiscal_year() FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.create_fiscal_year_budgets(p_year integer, p_budgets jsonb)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid;
  v_budget jsonb;
  v_key text;
  v_group_id uuid;
  v_amount numeric;
  v_carryover numeric;
  v_today date := (pg_catalog.statement_timestamp() AT TIME ZONE 'Asia/Tokyo')::date;
BEGIN
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'Password change required' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NULL OR auth.role() IS DISTINCT FROM 'authenticated' THEN
    RAISE EXCEPTION 'Authenticated user required' USING ERRCODE = '42501';
  END IF;
  v_actor := auth.uid();
  IF p_year IS NULL OR p_year NOT BETWEEN 2000 AND 2100
     OR p_budgets IS NULL OR pg_catalog.jsonb_typeof(p_budgets) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Invalid fiscal year input' USING ERRCODE = '22023';
  END IF;
  IF NOT (public.is_admin() OR public.has_role('会計')) THEN
    RAISE EXCEPTION 'Fiscal year permission required' USING ERRCODE = '42501';
  END IF;

  LOCK TABLE public.fiscal_years IN SHARE ROW EXCLUSIVE MODE;
  IF EXISTS (SELECT 1 FROM public.fiscal_years AS fy WHERE fy.year = p_year) THEN
    RAISE EXCEPTION 'Fiscal year already exists' USING ERRCODE = '23505';
  END IF;

  FOR v_budget IN SELECT value FROM pg_catalog.jsonb_array_elements(p_budgets) AS entries(value)
  LOOP
    IF pg_catalog.jsonb_typeof(v_budget) IS DISTINCT FROM 'object' THEN
      RAISE EXCEPTION 'Budget entry must be an object' USING ERRCODE = '22023';
    END IF;
    FOR v_key IN SELECT key FROM pg_catalog.jsonb_object_keys(v_budget) AS keys(key)
    LOOP
      IF v_key NOT IN ('groupId', 'amount', 'carryoverAmount') THEN
        RAISE EXCEPTION 'Unknown budget field' USING ERRCODE = '22023';
      END IF;
    END LOOP;
    IF pg_catalog.jsonb_typeof(v_budget -> 'groupId') IS DISTINCT FROM 'string'
       OR (v_budget ->> 'groupId') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       OR pg_catalog.jsonb_typeof(v_budget -> 'amount') IS DISTINCT FROM 'number'
       OR (v_budget ->> 'amount') !~ '^(0|[1-9][0-9]*)$' THEN
      RAISE EXCEPTION 'Invalid budget entry' USING ERRCODE = '22023';
    END IF;
    v_amount := (v_budget ->> 'amount')::numeric;
    IF v_amount > 2147483647 THEN
      RAISE EXCEPTION 'Budget amount is out of range' USING ERRCODE = '22023';
    END IF;
    IF v_budget ? 'carryoverAmount' THEN
      IF pg_catalog.jsonb_typeof(v_budget -> 'carryoverAmount') IS DISTINCT FROM 'number'
         OR (v_budget ->> 'carryoverAmount') !~ '^(0|[1-9][0-9]*)$' THEN
        RAISE EXCEPTION 'Invalid carryover amount' USING ERRCODE = '22023';
      END IF;
      v_carryover := (v_budget ->> 'carryoverAmount')::numeric;
      IF v_carryover > 2147483647 THEN
        RAISE EXCEPTION 'Carryover amount is out of range' USING ERRCODE = '22023';
      END IF;
    ELSE
      v_carryover := 0;
    END IF;
  END LOOP;

  INSERT INTO public.fiscal_years (year, start_date, end_date, is_current)
  VALUES (p_year, pg_catalog.make_date(p_year, 4, 1), pg_catalog.make_date(p_year + 1, 3, 31), false);
  FOR v_budget IN SELECT value FROM pg_catalog.jsonb_array_elements(p_budgets) AS entries(value)
  LOOP
    v_amount := (v_budget ->> 'amount')::numeric;
    v_carryover := CASE WHEN v_budget ? 'carryoverAmount'
      THEN (v_budget ->> 'carryoverAmount')::numeric ELSE 0 END;
    IF v_amount > 0 OR v_carryover > 0 THEN
      v_group_id := (v_budget ->> 'groupId')::uuid;
      INSERT INTO public.budgets (accounting_group_id, fiscal_year_id, amount, carryover_amount)
      VALUES (v_group_id, p_year, v_amount::integer, v_carryover::integer);
    END IF;
  END LOOP;
  IF EXISTS (
    SELECT 1 FROM public.fiscal_years AS target
    WHERE target.year = p_year
      AND target.start_date <= v_today
      AND target.end_date >= v_today
  ) THEN
    IF EXISTS (
      SELECT 1 FROM public.fiscal_years AS other
      WHERE other.year <> p_year
        AND other.start_date <= v_today
        AND other.end_date >= v_today
    ) THEN
      RAISE EXCEPTION 'Multiple fiscal-year periods contain today''s JST date'
        USING ERRCODE = '22023';
    END IF;

    UPDATE public.fiscal_years SET is_current = false WHERE is_current IS TRUE;
    UPDATE public.fiscal_years SET is_current = true WHERE year = p_year;
  END IF;
  RETURN p_year;
END;
$function$;

CREATE FUNCTION public.audit_member_password_reset_request(p_user_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid;
  v_audit_id uuid;
BEGIN
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'Password change required' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NULL OR auth.role() IS DISTINCT FROM 'authenticated' THEN
    RAISE EXCEPTION 'Authenticated user required' USING ERRCODE = '42501';
  END IF;
  v_actor := auth.uid();
  IF p_user_id IS NULL THEN
    RAISE EXCEPTION 'Target user is required' USING ERRCODE = '22023';
  END IF;
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin permission required' USING ERRCODE = '42501';
  END IF;
  IF p_user_id = v_actor THEN
    RAISE EXCEPTION 'Cannot request a password reset for yourself' USING ERRCODE = '42501';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM auth.users AS target WHERE target.id = p_user_id) THEN
    RAISE EXCEPTION 'Target user does not exist' USING ERRCODE = 'P0002';
  END IF;

  INSERT INTO public.audit_logs (
    table_name, record_id, action, old_data, new_data, changed_by,
    source, actor_kind, actor_label, operation_id
  )
  VALUES (
    'profiles', p_user_id::text, 'UPDATE', NULL,
    pg_catalog.jsonb_build_object(
      'event', 'password_reset_requested',
      'target_user_id', p_user_id::text
    ),
    v_actor, 'db_rpc', 'user', NULL, NULL
  )
  RETURNING id INTO v_audit_id;
  RETURN v_audit_id;
END;
$function$;

ALTER FUNCTION public.audit_member_password_reset_request(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.audit_member_password_reset_request(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.audit_member_password_reset_request(uuid) TO authenticated;

ALTER FUNCTION public.create_fiscal_year_budgets(integer, jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.create_fiscal_year_budgets(integer, jsonb)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_fiscal_year_budgets(integer, jsonb) TO authenticated;

DO $$
DECLARE
  j bigint;
  v_timezone text;
BEGIN
  IF current_user <> 'postgres' THEN
    RAISE EXCEPTION 'Run scheduler migration as postgres';
  END IF;
  v_timezone := pg_catalog.current_setting('cron.timezone', true);
  IF v_timezone IS NULL OR v_timezone NOT IN ('UTC', 'GMT') THEN
    RAISE EXCEPTION 'cron.timezone must be UTC or GMT; found %', coalesce(v_timezone, '<unset>');
  END IF;

  FOR j IN
    SELECT jobid FROM cron.job WHERE jobname = 'update-fiscal-year'
  LOOP
    PERFORM cron.unschedule(j);
  END LOOP;

  PERFORM cron.schedule(
    'update-fiscal-year',
    '0 15 * * *',
    'SELECT private.rollover_fiscal_year();'
  );
END;
$$;

COMMIT;
