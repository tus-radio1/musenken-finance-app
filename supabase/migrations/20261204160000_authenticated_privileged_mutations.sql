BEGIN;

CREATE TABLE private.member_initializations (
  user_id uuid PRIMARY KEY
);
ALTER TABLE private.member_initializations OWNER TO postgres;
REVOKE ALL ON TABLE private.member_initializations FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.initialize_member(
  p_user_id uuid,
  p_name text,
  p_student_number text,
  p_grade integer
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid;
  v_metadata jsonb;
  v_role_count bigint;
  v_role_id uuid;
BEGIN
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'Password change required' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NULL OR auth.role() IS DISTINCT FROM 'authenticated' THEN
    RAISE EXCEPTION 'Authenticated user required' USING ERRCODE = '42501';
  END IF;
  v_actor := auth.uid();

  IF p_user_id IS NULL OR p_name IS NULL OR p_name = ''
     OR p_student_number IS NULL OR p_student_number !~ '^[0-9]{7}$'
     OR p_grade IS NULL OR p_grade NOT BETWEEN 1 AND 4 THEN
    RAISE EXCEPTION 'Invalid member input' USING ERRCODE = '22023';
  END IF;

  LOCK TABLE public.user_roles IN SHARE ROW EXCLUSIVE MODE;
  LOCK TABLE public.roles IN SHARE MODE;
  IF NOT (public.is_admin() OR public.has_role('会計')
          OR public.has_role('部長') OR public.has_role('副部長')) THEN
    RAISE EXCEPTION 'Member management permission required' USING ERRCODE = '42501';
  END IF;

  SELECT u.raw_app_meta_data INTO v_metadata
  FROM auth.users AS u
  WHERE u.id = p_user_id
  FOR UPDATE;
  IF NOT FOUND OR v_metadata -> 'audit_member_provisioning' IS DISTINCT FROM
    pg_catalog.jsonb_build_object(
      'actor_id', v_actor,
      'name', p_name,
      'student_number', p_student_number,
      'grade', p_grade
    ) THEN
    RAISE EXCEPTION 'Member provisioning binding is invalid' USING ERRCODE = '42501';
  END IF;

  IF EXISTS (SELECT 1 FROM private.member_initializations WHERE user_id = p_user_id)
     OR EXISTS (SELECT 1 FROM public.profiles WHERE id = p_user_id) THEN
    RAISE EXCEPTION 'Member initialization is not available' USING ERRCODE = '42501';
  END IF;

  SELECT pg_catalog.count(*) INTO v_role_count
  FROM public.roles AS r
  WHERE r.name = '仮部員' AND r.accounting_group_id IS NULL;
  IF v_role_count <> 1 THEN
    RAISE EXCEPTION 'Provisional member role is missing or ambiguous' USING ERRCODE = 'P0002';
  END IF;
  SELECT r.id INTO v_role_id
  FROM public.roles AS r
  WHERE r.name = '仮部員' AND r.accounting_group_id IS NULL;

  INSERT INTO public.profiles (id, name, student_number, grade, updated_at)
  VALUES (p_user_id, p_name, p_student_number, p_grade, pg_catalog.now())
  ON CONFLICT (id) DO UPDATE SET
    name = EXCLUDED.name,
    student_number = EXCLUDED.student_number,
    grade = EXCLUDED.grade,
    updated_at = EXCLUDED.updated_at;
  INSERT INTO public.user_roles (user_id, role_id) VALUES (p_user_id, v_role_id);
  INSERT INTO private.member_initializations (user_id) VALUES (p_user_id);
  RETURN p_user_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.update_member(
  p_user_id uuid,
  p_name text,
  p_student_number text,
  p_grade integer,
  p_role_ids uuid[]
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid;
  v_admin boolean;
  v_requested uuid[];
BEGIN
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'Password change required' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NULL OR auth.role() IS DISTINCT FROM 'authenticated' THEN
    RAISE EXCEPTION 'Authenticated user required' USING ERRCODE = '42501';
  END IF;
  v_actor := auth.uid();

  IF p_user_id IS NULL OR p_name IS NULL OR p_name = ''
     OR p_student_number IS NULL OR p_student_number !~ '^[0-9]{7}$'
     OR p_grade IS NULL OR p_grade NOT BETWEEN 0 AND 4
     OR p_role_ids IS NULL THEN
    RAISE EXCEPTION 'Invalid member input' USING ERRCODE = '22023';
  END IF;
  IF pg_catalog.array_position(p_role_ids, NULL) IS NOT NULL THEN
    RAISE EXCEPTION 'Role ids cannot contain NULL' USING ERRCODE = '22023';
  END IF;
  SELECT COALESCE(pg_catalog.array_agg(ids.role_id ORDER BY ids.role_id), ARRAY[]::uuid[])
  INTO v_requested
  FROM (SELECT DISTINCT role_id FROM pg_catalog.unnest(p_role_ids) AS requested(role_id)) AS ids;

  LOCK TABLE public.user_roles IN SHARE ROW EXCLUSIVE MODE;
  LOCK TABLE public.roles IN SHARE MODE;
  v_admin := public.is_admin();
  IF NOT (v_admin OR public.has_role('会計')
          OR public.has_role('部長') OR public.has_role('副部長')) THEN
    RAISE EXCEPTION 'Member management permission required' USING ERRCODE = '42501';
  END IF;

  PERFORM 1 FROM public.profiles AS p WHERE p.id = p_user_id AND p.deleted_at IS NULL FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Member not found' USING ERRCODE = 'P0002';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_catalog.unnest(v_requested) AS requested(role_id)
    WHERE NOT EXISTS (SELECT 1 FROM public.roles AS r WHERE r.id = requested.role_id)
  ) THEN
    RAISE EXCEPTION 'Unknown role id' USING ERRCODE = '22023';
  END IF;
  IF NOT v_admin AND EXISTS (
    SELECT 1
    FROM public.user_roles AS ur
    JOIN public.roles AS r ON r.id = ur.role_id
    WHERE ur.user_id = p_user_id
      AND NOT (ur.role_id = ANY(v_requested))
      AND (r.type IS DISTINCT FROM 'general' OR r.accounting_group_id IS NOT NULL
           OR r.name IN ('会計', '部長', '副部長'))
  ) THEN
    RAISE EXCEPTION 'Protected role requires admin' USING ERRCODE = '42501';
  END IF;
  IF NOT v_admin AND EXISTS (
    SELECT 1 FROM pg_catalog.unnest(v_requested) AS requested(role_id)
    JOIN public.roles AS r ON r.id = requested.role_id
    WHERE NOT EXISTS (
      SELECT 1 FROM public.user_roles AS ur
      WHERE ur.user_id = p_user_id AND ur.role_id = requested.role_id
    )
      AND (r.type IS DISTINCT FROM 'general' OR r.accounting_group_id IS NOT NULL
           OR r.name IN ('会計', '部長', '副部長'))
  ) THEN
    RAISE EXCEPTION 'Protected role requires admin' USING ERRCODE = '42501';
  END IF;

  UPDATE public.profiles AS p
  SET name = p_name, student_number = p_student_number, grade = p_grade,
      updated_at = pg_catalog.now()
  WHERE p.id = p_user_id AND p.deleted_at IS NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Member not found' USING ERRCODE = 'P0002';
  END IF;
  DELETE FROM public.user_roles AS ur
  WHERE ur.user_id = p_user_id AND NOT (ur.role_id = ANY(v_requested));
  INSERT INTO public.user_roles (user_id, role_id)
  SELECT p_user_id, requested.role_id
  FROM pg_catalog.unnest(v_requested) AS requested(role_id)
  WHERE NOT EXISTS (
    SELECT 1 FROM public.user_roles AS ur
    WHERE ur.user_id = p_user_id AND ur.role_id = requested.role_id
  );
  RETURN p_user_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.retire_member(p_user_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid;
  v_admin boolean;
  v_alumni_count bigint;
  v_alumni_id uuid;
BEGIN
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'Password change required' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NULL OR auth.role() IS DISTINCT FROM 'authenticated' THEN
    RAISE EXCEPTION 'Authenticated user required' USING ERRCODE = '42501';
  END IF;
  v_actor := auth.uid();
  IF p_user_id IS NULL THEN
    RAISE EXCEPTION 'Member id is required' USING ERRCODE = '22023';
  END IF;

  LOCK TABLE public.user_roles IN SHARE ROW EXCLUSIVE MODE;
  LOCK TABLE public.roles IN SHARE MODE;
  v_admin := public.is_admin();
  IF NOT (v_admin OR public.has_role('会計')
          OR public.has_role('部長') OR public.has_role('副部長')) THEN
    RAISE EXCEPTION 'Member management permission required' USING ERRCODE = '42501';
  END IF;
  PERFORM 1 FROM public.profiles AS p WHERE p.id = p_user_id AND p.deleted_at IS NULL FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Member not found' USING ERRCODE = 'P0002';
  END IF;
  IF NOT v_admin AND EXISTS (
    SELECT 1 FROM public.user_roles AS ur
    JOIN public.roles AS r ON r.id = ur.role_id
    WHERE ur.user_id = p_user_id
      AND (r.type IS DISTINCT FROM 'general' OR r.accounting_group_id IS NOT NULL
           OR r.name IN ('会計', '部長', '副部長'))
  ) THEN
    RAISE EXCEPTION 'Protected member requires admin' USING ERRCODE = '42501';
  END IF;

  SELECT pg_catalog.count(*) INTO v_alumni_count
  FROM public.roles AS r WHERE r.name = 'OB・OG';
  IF v_alumni_count <> 1 THEN
    RAISE EXCEPTION 'Alumni role is missing or ambiguous' USING ERRCODE = 'P0002';
  END IF;
  SELECT r.id INTO v_alumni_id FROM public.roles AS r WHERE r.name = 'OB・OG';
  IF NOT v_admin AND EXISTS (
    SELECT 1 FROM public.roles AS r
    WHERE r.id = v_alumni_id
      AND (r.type IS DISTINCT FROM 'general' OR r.accounting_group_id IS NOT NULL
           OR r.name IN ('会計', '部長', '副部長'))
  ) THEN
    RAISE EXCEPTION 'Protected role requires admin' USING ERRCODE = '42501';
  END IF;

  UPDATE public.profiles AS p SET grade = 0, updated_at = pg_catalog.now()
  WHERE p.id = p_user_id AND p.deleted_at IS NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Member not found' USING ERRCODE = 'P0002';
  END IF;
  INSERT INTO public.user_roles (user_id, role_id)
  SELECT p_user_id, v_alumni_id
  WHERE NOT EXISTS (
    SELECT 1 FROM public.user_roles AS ur
    WHERE ur.user_id = p_user_id AND ur.role_id = v_alumni_id
  );
  DELETE FROM public.user_roles AS ur
  WHERE ur.user_id = p_user_id AND ur.role_id <> v_alumni_id;
  RETURN p_user_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.upsert_budget(
  p_group_id uuid,
  p_amount integer,
  p_fiscal_year integer DEFAULT NULL,
  p_carryover_amount integer DEFAULT 0
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid;
  v_admin boolean;
  v_accounting boolean;
  v_year integer;
  v_is_current boolean;
  v_year_count bigint;
  v_budget_id uuid;
BEGIN
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'Password change required' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NULL OR auth.role() IS DISTINCT FROM 'authenticated' THEN
    RAISE EXCEPTION 'Authenticated user required' USING ERRCODE = '42501';
  END IF;
  v_actor := auth.uid();
  IF p_group_id IS NULL OR p_amount IS NULL OR p_carryover_amount IS NULL
     OR p_amount < 0 OR p_carryover_amount < 0
     OR (p_fiscal_year IS NOT NULL AND p_fiscal_year NOT BETWEEN 2000 AND 2100) THEN
    RAISE EXCEPTION 'Invalid budget input' USING ERRCODE = '22023';
  END IF;

  LOCK TABLE public.fiscal_years IN SHARE MODE;
  v_admin := public.is_admin();
  v_accounting := public.has_role('会計');
  IF p_fiscal_year IS NULL THEN
    SELECT pg_catalog.count(*) INTO v_year_count
    FROM public.fiscal_years AS fy WHERE fy.is_current IS TRUE;
    IF v_year_count <> 1 THEN
      RAISE EXCEPTION 'Exactly one current fiscal year is required' USING ERRCODE = 'P0002';
    END IF;
    SELECT fy.year, fy.is_current INTO v_year, v_is_current
    FROM public.fiscal_years AS fy WHERE fy.is_current IS TRUE;
  ELSE
    SELECT fy.year, fy.is_current INTO v_year, v_is_current
    FROM public.fiscal_years AS fy WHERE fy.year = p_fiscal_year;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Fiscal year not found' USING ERRCODE = 'P0002';
    END IF;
  END IF;
  IF NOT v_admin AND NOT (v_accounting AND v_is_current IS TRUE) THEN
    RAISE EXCEPTION 'Budget permission required' USING ERRCODE = '42501';
  END IF;

  INSERT INTO public.budgets (accounting_group_id, fiscal_year_id, amount, carryover_amount)
  VALUES (p_group_id, v_year, p_amount, p_carryover_amount)
  ON CONFLICT (accounting_group_id, fiscal_year_id) DO UPDATE
  SET amount = EXCLUDED.amount, carryover_amount = EXCLUDED.carryover_amount
  RETURNING id INTO v_budget_id;
  RETURN v_budget_id;
END;
$function$;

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
  RETURN p_year;
END;
$function$;

CREATE OR REPLACE FUNCTION public.toggle_accounting_group_active(p_group_id uuid, p_is_active boolean)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid;
  v_group_id uuid;
BEGIN
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'Password change required' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NULL OR auth.role() IS DISTINCT FROM 'authenticated' THEN
    RAISE EXCEPTION 'Authenticated user required' USING ERRCODE = '42501';
  END IF;
  v_actor := auth.uid();
  IF p_group_id IS NULL OR p_is_active IS NULL THEN
    RAISE EXCEPTION 'Group id and active state are required' USING ERRCODE = '22023';
  END IF;
  IF NOT (public.is_admin() OR public.has_role('会計')) THEN
    RAISE EXCEPTION 'Group management permission required' USING ERRCODE = '42501';
  END IF;
  UPDATE public.accounting_groups AS ag SET is_active = p_is_active
  WHERE ag.id = p_group_id RETURNING ag.id INTO v_group_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Accounting group not found' USING ERRCODE = 'P0002';
  END IF;
  RETURN v_group_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.delete_group_year_data(p_group_id uuid, p_fiscal_year integer)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid;
  v_admin boolean;
  v_accounting boolean;
  v_is_current boolean;
BEGIN
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'Password change required' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NULL OR auth.role() IS DISTINCT FROM 'authenticated' THEN
    RAISE EXCEPTION 'Authenticated user required' USING ERRCODE = '42501';
  END IF;
  v_actor := auth.uid();
  IF p_group_id IS NULL OR p_fiscal_year IS NULL OR p_fiscal_year NOT BETWEEN 2000 AND 2100 THEN
    RAISE EXCEPTION 'Invalid group year input' USING ERRCODE = '22023';
  END IF;
  v_admin := public.is_admin();
  v_accounting := public.has_role('会計');
  IF NOT (v_admin OR v_accounting) THEN
    RAISE EXCEPTION 'Group management permission required' USING ERRCODE = '42501';
  END IF;
  LOCK TABLE public.fiscal_years IN SHARE MODE;
  SELECT fy.is_current INTO v_is_current FROM public.fiscal_years AS fy WHERE fy.year = p_fiscal_year;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Fiscal year not found' USING ERRCODE = 'P0002';
  END IF;
  IF NOT v_admin AND v_is_current IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'Budget permission required' USING ERRCODE = '42501';
  END IF;
  DELETE FROM public.transactions AS t
  WHERE t.accounting_group_id = p_group_id AND t.fiscal_year_id = p_fiscal_year;
  DELETE FROM public.budgets AS b
  WHERE b.accounting_group_id = p_group_id AND b.fiscal_year_id = p_fiscal_year;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_accounting_group(
  p_name text,
  p_type text,
  p_fiscal_year integer DEFAULT NULL,
  p_amount integer DEFAULT 0,
  p_carryover_amount integer DEFAULT 0
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid;
  v_admin boolean;
  v_accounting boolean;
  v_is_current boolean;
  v_group_id uuid;
BEGIN
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'Password change required' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NULL OR auth.role() IS DISTINCT FROM 'authenticated' THEN
    RAISE EXCEPTION 'Authenticated user required' USING ERRCODE = '42501';
  END IF;
  v_actor := auth.uid();
  IF p_name IS NULL OR pg_catalog.char_length(p_name) NOT BETWEEN 1 AND 100
     OR p_type IS NULL OR pg_catalog.char_length(p_type) NOT BETWEEN 1 AND 100
     OR p_amount IS NULL OR p_carryover_amount IS NULL THEN
    RAISE EXCEPTION 'Invalid accounting group input' USING ERRCODE = '22023';
  END IF;
  v_admin := public.is_admin();
  v_accounting := public.has_role('会計');
  IF NOT (v_admin OR v_accounting) THEN
    RAISE EXCEPTION 'Group management permission required' USING ERRCODE = '42501';
  END IF;
  IF p_fiscal_year IS NOT NULL THEN
    LOCK TABLE public.fiscal_years IN SHARE MODE;
    SELECT fy.is_current INTO v_is_current
    FROM public.fiscal_years AS fy WHERE fy.year = p_fiscal_year;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Fiscal year not found' USING ERRCODE = 'P0002';
    END IF;
    IF NOT v_admin AND v_is_current IS DISTINCT FROM true THEN
      RAISE EXCEPTION 'Budget permission required' USING ERRCODE = '42501';
    END IF;
  END IF;

  INSERT INTO public.accounting_groups (name, type, is_active)
  VALUES (p_name, p_type, true)
  RETURNING id INTO v_group_id;
  IF p_fiscal_year IS NOT NULL THEN
    INSERT INTO public.budgets (accounting_group_id, fiscal_year_id, amount, carryover_amount)
    VALUES (v_group_id, p_fiscal_year, p_amount, p_carryover_amount);
  END IF;
  RETURN v_group_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.update_own_subsidy_item(
  p_id uuid,
  p_expected_status public.subsidy_status,
  p_patch jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_actor uuid;
  v_item public.subsidy_items%ROWTYPE;
  v_key text;
  v_allowed text[];
  v_next_receipt text;
  v_next_evidence text;
  v_result jsonb;
BEGIN
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'Password change required' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NULL OR auth.role() IS DISTINCT FROM 'authenticated' THEN
    RAISE EXCEPTION 'Authenticated user required' USING ERRCODE = '42501';
  END IF;
  v_actor := auth.uid();
  IF p_id IS NULL OR p_expected_status IS NULL OR p_patch IS NULL
     OR pg_catalog.jsonb_typeof(p_patch) IS DISTINCT FROM 'object' THEN
    RAISE EXCEPTION 'Invalid subsidy patch' USING ERRCODE = '22023';
  END IF;
  IF p_expected_status NOT IN ('pending'::public.subsidy_status, 'approved'::public.subsidy_status) THEN
    RAISE EXCEPTION 'Subsidy status is not applicant-editable' USING ERRCODE = '22023';
  END IF;

  SELECT si.* INTO v_item FROM public.subsidy_items AS si
  WHERE si.id = p_id AND si.deleted_at IS NULL FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Subsidy item not found' USING ERRCODE = 'P0002';
  END IF;
  IF v_item.applicant_id IS DISTINCT FROM v_actor THEN
    RAISE EXCEPTION 'Subsidy item owner required' USING ERRCODE = '42501';
  END IF;
  IF v_item.status IS DISTINCT FROM p_expected_status
     OR v_item.status NOT IN ('pending'::public.subsidy_status, 'approved'::public.subsidy_status) THEN
    RAISE EXCEPTION 'Subsidy item is missing or stale' USING ERRCODE = 'P0002';
  END IF;
  IF v_item.status = 'pending'::public.subsidy_status THEN
    v_allowed := ARRAY['category', 'term', 'expense_type', 'income_type', 'date',
      'accounting_group_id', 'name', 'requested_amount', 'justification',
      'usage_period', 'remarks', 'evidence_url'];
  ELSE
    v_allowed := ARRAY['receipt_url', 'remarks'];
  END IF;
  FOR v_key IN SELECT key FROM pg_catalog.jsonb_object_keys(p_patch) AS keys(key)
  LOOP
    IF NOT (v_key = ANY(v_allowed)) THEN
      RAISE EXCEPTION 'Unsupported subsidy field' USING ERRCODE = '22023';
    END IF;
  END LOOP;

  IF p_patch ? 'category' AND (pg_catalog.jsonb_typeof(p_patch -> 'category') IS DISTINCT FROM 'string'
      OR (p_patch ->> 'category') NOT IN ('activity', 'league', 'special')) THEN
    RAISE EXCEPTION 'Invalid subsidy category' USING ERRCODE = '22023';
  END IF;
  IF p_patch ? 'expense_type' AND (pg_catalog.jsonb_typeof(p_patch -> 'expense_type') IS DISTINCT FROM 'string'
      OR (p_patch ->> 'expense_type') NOT IN ('facility', 'participation', 'equipment', 'registration', 'travel', 'accommodation', 'other', 'tournament', 'expensive_goods')) THEN
    RAISE EXCEPTION 'Invalid subsidy expense type' USING ERRCODE = '22023';
  END IF;
  IF p_patch ? 'income_type' AND (pg_catalog.jsonb_typeof(p_patch -> 'income_type') IS DISTINCT FROM 'string'
      OR (p_patch ->> 'income_type') NOT IN ('income', 'expense')) THEN
    RAISE EXCEPTION 'Invalid subsidy income type' USING ERRCODE = '22023';
  END IF;
  IF p_patch ? 'term' AND (pg_catalog.jsonb_typeof(p_patch -> 'term') IS DISTINCT FROM 'number'
      OR (p_patch ->> 'term') !~ '^[1-3]$') THEN
    RAISE EXCEPTION 'Invalid subsidy term' USING ERRCODE = '22023';
  END IF;
  IF p_patch ? 'accounting_group_id' AND (pg_catalog.jsonb_typeof(p_patch -> 'accounting_group_id') IS DISTINCT FROM 'string'
      OR (p_patch ->> 'accounting_group_id') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$') THEN
    RAISE EXCEPTION 'Invalid accounting group id' USING ERRCODE = '22023';
  END IF;
  IF p_patch ? 'name' AND (pg_catalog.jsonb_typeof(p_patch -> 'name') IS DISTINCT FROM 'string'
      OR pg_catalog.char_length(p_patch ->> 'name') < 1) THEN
    RAISE EXCEPTION 'Invalid subsidy name' USING ERRCODE = '22023';
  END IF;
  IF p_patch ? 'requested_amount' AND (pg_catalog.jsonb_typeof(p_patch -> 'requested_amount') IS DISTINCT FROM 'number'
      OR (p_patch ->> 'requested_amount') !~ '^[1-9][0-9]*$'
      OR pg_catalog.char_length(p_patch ->> 'requested_amount') > 10
      OR (p_patch ->> 'requested_amount')::numeric > 2147483647) THEN
    RAISE EXCEPTION 'Invalid requested amount' USING ERRCODE = '22023';
  END IF;
  IF p_patch ? 'date' THEN
    IF pg_catalog.jsonb_typeof(p_patch -> 'date') IS DISTINCT FROM 'string'
       OR (p_patch ->> 'date') !~ '^\d{4}-\d{2}-\d{2}$' THEN
      RAISE EXCEPTION 'Invalid subsidy date' USING ERRCODE = '22023';
    END IF;
    BEGIN
      IF pg_catalog.to_char((p_patch ->> 'date')::date, 'YYYY-MM-DD') <> p_patch ->> 'date' THEN
        RAISE EXCEPTION 'Invalid subsidy date' USING ERRCODE = '22023';
      END IF;
    EXCEPTION WHEN invalid_datetime_format OR datetime_field_overflow THEN
      RAISE EXCEPTION 'Invalid subsidy date' USING ERRCODE = '22023';
    END;
  END IF;
  IF p_patch ? 'justification' AND pg_catalog.jsonb_typeof(p_patch -> 'justification') IS DISTINCT FROM 'string' THEN
    RAISE EXCEPTION 'Invalid justification' USING ERRCODE = '22023';
  END IF;
  IF p_patch ? 'usage_period' AND pg_catalog.jsonb_typeof(p_patch -> 'usage_period') IS DISTINCT FROM 'string' THEN
    RAISE EXCEPTION 'Invalid usage period' USING ERRCODE = '22023';
  END IF;
  IF p_patch ? 'remarks' AND pg_catalog.jsonb_typeof(p_patch -> 'remarks') NOT IN ('string', 'null') THEN
    RAISE EXCEPTION 'Invalid remarks' USING ERRCODE = '22023';
  END IF;
  IF p_patch ? 'receipt_url' AND pg_catalog.jsonb_typeof(p_patch -> 'receipt_url') NOT IN ('string', 'null') THEN
    RAISE EXCEPTION 'Invalid receipt path' USING ERRCODE = '22023';
  END IF;
  IF p_patch ? 'evidence_url' AND pg_catalog.jsonb_typeof(p_patch -> 'evidence_url') NOT IN ('string', 'null') THEN
    RAISE EXCEPTION 'Invalid evidence path' USING ERRCODE = '22023';
  END IF;

  v_next_receipt := CASE WHEN p_patch ? 'receipt_url' THEN NULLIF(p_patch ->> 'receipt_url', '') ELSE v_item.receipt_url END;
  v_next_evidence := CASE WHEN p_patch ? 'evidence_url' THEN NULLIF(p_patch ->> 'evidence_url', '') ELSE v_item.evidence_url END;
  IF v_next_receipt IS DISTINCT FROM v_item.receipt_url AND v_next_receipt IS NOT NULL
     AND NOT public.is_receipt_path_owned_by_caller(v_next_receipt) THEN
    RAISE EXCEPTION 'Receipt path is outside caller prefix' USING ERRCODE = '42501';
  END IF;
  IF v_next_evidence IS DISTINCT FROM v_item.evidence_url AND v_next_evidence IS NOT NULL
     AND NOT public.is_receipt_path_owned_by_caller(v_next_evidence) THEN
    RAISE EXCEPTION 'Evidence path is outside caller prefix' USING ERRCODE = '42501';
  END IF;

  IF p_patch <> '{}'::jsonb THEN
    UPDATE public.subsidy_items AS si SET
      category = CASE WHEN p_patch ? 'category' THEN (p_patch ->> 'category')::public.subsidy_category ELSE si.category END,
      term = CASE WHEN p_patch ? 'term' THEN (p_patch ->> 'term')::integer ELSE si.term END,
      expense_type = CASE WHEN p_patch ? 'expense_type' THEN (p_patch ->> 'expense_type')::public.subsidy_expense_type ELSE si.expense_type END,
      income_type = CASE WHEN p_patch ? 'income_type' THEN (p_patch ->> 'income_type')::public.income_type ELSE si.income_type END,
      date = CASE WHEN p_patch ? 'date' THEN (p_patch ->> 'date')::date ELSE si.date END,
      accounting_group_id = CASE WHEN p_patch ? 'accounting_group_id' THEN (p_patch ->> 'accounting_group_id')::uuid ELSE si.accounting_group_id END,
      name = CASE WHEN p_patch ? 'name' THEN p_patch ->> 'name' ELSE si.name END,
      requested_amount = CASE WHEN p_patch ? 'requested_amount' THEN (p_patch ->> 'requested_amount')::integer ELSE si.requested_amount END,
      justification = CASE WHEN p_patch ? 'justification' THEN p_patch ->> 'justification' ELSE si.justification END,
      usage_period = CASE WHEN p_patch ? 'usage_period' THEN p_patch ->> 'usage_period' ELSE si.usage_period END,
      remarks = CASE WHEN p_patch ? 'remarks' THEN p_patch ->> 'remarks' ELSE si.remarks END,
      receipt_url = v_next_receipt,
      evidence_url = v_next_evidence
    WHERE si.id = p_id AND si.applicant_id = v_actor AND si.status = p_expected_status AND si.deleted_at IS NULL
    RETURNING si.receipt_url, si.evidence_url INTO v_next_receipt, v_next_evidence;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Subsidy item is missing or stale' USING ERRCODE = 'P0002';
    END IF;
  END IF;
  v_result := pg_catalog.jsonb_build_object(
    'id', p_id,
    'old_receipt_url', v_item.receipt_url,
    'old_evidence_url', v_item.evidence_url,
    'new_receipt_url', v_next_receipt,
    'new_evidence_url', v_next_evidence
  );
  RETURN v_result;
END;
$function$;

ALTER FUNCTION public.initialize_member(uuid, text, text, integer) OWNER TO postgres;
ALTER FUNCTION public.update_member(uuid, text, text, integer, uuid[]) OWNER TO postgres;
ALTER FUNCTION public.retire_member(uuid) OWNER TO postgres;
ALTER FUNCTION public.upsert_budget(uuid, integer, integer, integer) OWNER TO postgres;
ALTER FUNCTION public.create_fiscal_year_budgets(integer, jsonb) OWNER TO postgres;
ALTER FUNCTION public.toggle_accounting_group_active(uuid, boolean) OWNER TO postgres;
ALTER FUNCTION public.delete_group_year_data(uuid, integer) OWNER TO postgres;
ALTER FUNCTION public.create_accounting_group(text, text, integer, integer, integer) OWNER TO postgres;
ALTER FUNCTION public.update_own_subsidy_item(uuid, public.subsidy_status, jsonb) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.initialize_member(uuid, text, text, integer) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.update_member(uuid, text, text, integer, uuid[]) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.retire_member(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.upsert_budget(uuid, integer, integer, integer) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_fiscal_year_budgets(integer, jsonb) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.toggle_accounting_group_active(uuid, boolean) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.delete_group_year_data(uuid, integer) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_accounting_group(text, text, integer, integer, integer) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.update_own_subsidy_item(uuid, public.subsidy_status, jsonb) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.initialize_member(uuid, text, text, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.update_member(uuid, text, text, integer, uuid[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.retire_member(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.upsert_budget(uuid, integer, integer, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_fiscal_year_budgets(integer, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.toggle_accounting_group_active(uuid, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.delete_group_year_data(uuid, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_accounting_group(text, text, integer, integer, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.update_own_subsidy_item(uuid, public.subsidy_status, jsonb) TO authenticated;

COMMIT;
