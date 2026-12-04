-- Enforce temporary-password expiry during token issuance and keep flagged
-- authenticated users out of PostgREST data paths until they change password.

CREATE OR REPLACE FUNCTION public.custom_access_token_hook(event jsonb)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  claims jsonb := event -> 'claims';
  app_metadata jsonb := claims -> 'app_metadata';
  expiry_text text;
  expires_at timestamptz;
BEGIN
  IF app_metadata -> 'must_change_password' = 'true'::jsonb THEN
    expiry_text := app_metadata ->> 'temp_password_expires_at';
    IF expiry_text IS NULL THEN
      RETURN jsonb_build_object(
        'error', jsonb_build_object('http_code', 403, 'message', 'temp_password_expired')
      );
    END IF;

    BEGIN
      expires_at := expiry_text::timestamptz;
    EXCEPTION
      WHEN invalid_datetime_format OR datetime_field_overflow THEN
        RETURN jsonb_build_object(
          'error', jsonb_build_object('http_code', 403, 'message', 'temp_password_expired')
        );
    END;

    IF expires_at IS NULL OR expires_at <= pg_catalog.now() THEN
      RETURN jsonb_build_object(
        'error', jsonb_build_object('http_code', 403, 'message', 'temp_password_expired')
      );
    END IF;
  END IF;

  RETURN jsonb_build_object('claims', claims);
END;
$$;

GRANT USAGE ON SCHEMA public TO supabase_auth_admin;
GRANT EXECUTE ON FUNCTION public.custom_access_token_hook(jsonb) TO supabase_auth_admin;
REVOKE EXECUTE ON FUNCTION public.custom_access_token_hook(jsonb) FROM PUBLIC, anon, authenticated;

-- This helper reads only the signed JWT claim. Existing JWTs can remain valid
-- until expiry; the accepted residual window is the configured JWT lifetime.
CREATE OR REPLACE FUNCTION public.password_change_pending()
RETURNS boolean
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT COALESCE(
    auth.jwt() -> 'app_metadata' -> 'must_change_password' = 'true'::jsonb,
    false
  );
$$;
REVOKE ALL ON FUNCTION public.password_change_pending() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.password_change_pending() TO authenticated;

-- One restrictive policy closes SELECT and all write paths while preserving
-- every existing permissive policy for users without the temporary flag.
CREATE POLICY temp_password_gate_profiles
  ON public.profiles AS RESTRICTIVE FOR ALL TO authenticated
  USING (NOT (SELECT public.password_change_pending()))
  WITH CHECK (NOT (SELECT public.password_change_pending()));
CREATE POLICY temp_password_gate_accounting_groups
  ON public.accounting_groups AS RESTRICTIVE FOR ALL TO authenticated
  USING (NOT (SELECT public.password_change_pending()))
  WITH CHECK (NOT (SELECT public.password_change_pending()));
CREATE POLICY temp_password_gate_fiscal_years
  ON public.fiscal_years AS RESTRICTIVE FOR ALL TO authenticated
  USING (NOT (SELECT public.password_change_pending()))
  WITH CHECK (NOT (SELECT public.password_change_pending()));
CREATE POLICY temp_password_gate_budgets
  ON public.budgets AS RESTRICTIVE FOR ALL TO authenticated
  USING (NOT (SELECT public.password_change_pending()))
  WITH CHECK (NOT (SELECT public.password_change_pending()));
CREATE POLICY temp_password_gate_roles
  ON public.roles AS RESTRICTIVE FOR ALL TO authenticated
  USING (NOT (SELECT public.password_change_pending()))
  WITH CHECK (NOT (SELECT public.password_change_pending()));
CREATE POLICY temp_password_gate_user_roles
  ON public.user_roles AS RESTRICTIVE FOR ALL TO authenticated
  USING (NOT (SELECT public.password_change_pending()))
  WITH CHECK (NOT (SELECT public.password_change_pending()));
CREATE POLICY temp_password_gate_subsidy_items
  ON public.subsidy_items AS RESTRICTIVE FOR ALL TO authenticated
  USING (NOT (SELECT public.password_change_pending()))
  WITH CHECK (NOT (SELECT public.password_change_pending()));
CREATE POLICY temp_password_gate_transactions
  ON public.transactions AS RESTRICTIVE FOR ALL TO authenticated
  USING (NOT (SELECT public.password_change_pending()))
  WITH CHECK (NOT (SELECT public.password_change_pending()));
CREATE POLICY temp_password_gate_financial_accounts
  ON public.financial_accounts AS RESTRICTIVE FOR ALL TO authenticated
  USING (NOT (SELECT public.password_change_pending()))
  WITH CHECK (NOT (SELECT public.password_change_pending()));
CREATE POLICY temp_password_gate_audit_logs
  ON public.audit_logs AS RESTRICTIVE FOR ALL TO authenticated
  USING (NOT (SELECT public.password_change_pending()))
  WITH CHECK (NOT (SELECT public.password_change_pending()));
CREATE POLICY temp_password_gate_system_config
  ON public.system_config AS RESTRICTIVE FOR ALL TO authenticated
  USING (NOT (SELECT public.password_change_pending()))
  WITH CHECK (NOT (SELECT public.password_change_pending()));

-- RLS helper functions must return false rather than raise while policies are
-- evaluating. The restrictive policies above remain the final enforcement.
CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
STABLE
AS $$
  SELECT NOT public.password_change_pending() AND EXISTS (
    SELECT 1
    FROM public.user_roles ur
    JOIN public.roles r ON r.id = ur.role_id
    WHERE ur.user_id = auth.uid()
      AND r.type = 'admin'
  );
$$;

CREATE OR REPLACE FUNCTION public.has_role(role_name text)
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
STABLE
AS $$
  SELECT NOT public.password_change_pending() AND EXISTS (
    SELECT 1
    FROM public.user_roles ur
    JOIN public.roles r ON r.id = ur.role_id
    WHERE ur.user_id = auth.uid()
      AND r.name = role_name
  );
$$;

CREATE OR REPLACE FUNCTION public.is_club_group(p_accounting_group_id uuid)
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
STABLE
AS $$
  SELECT NOT public.password_change_pending() AND EXISTS (
    SELECT 1 FROM public.accounting_groups
    WHERE id = p_accounting_group_id AND type = 'club'
  );
$$;

CREATE OR REPLACE FUNCTION public.is_accounting_or_admin()
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = ''
AS $$
  SELECT NOT public.password_change_pending()
    AND (public.is_admin() OR public.has_role('会計'));
$$;

CREATE OR REPLACE FUNCTION public.can_view_club_ledger()
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = ''
AS $$
  SELECT NOT public.password_change_pending()
    AND (public.is_admin()
      OR public.has_role('会計')
      OR public.has_role('部長')
      OR public.has_role('副部長'));
$$;

CREATE OR REPLACE FUNCTION public.can_file_into_group(p_group_id uuid)
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = ''
AS $$
  SELECT NOT public.password_change_pending() AND EXISTS (
    SELECT 1 FROM public.accounting_groups g
    WHERE g.id = p_group_id
      AND CASE WHEN g.type = 'club' THEN public.is_accounting_or_admin()
        ELSE public.is_admin() OR public.has_role('会計')
          OR public.has_role('部長') OR public.has_role('副部長')
          OR g.type = 'general' OR g.type IS NULL
          OR EXISTS (
            SELECT 1 FROM public.user_roles ur
            JOIN public.roles r ON r.id = ur.role_id
            WHERE ur.user_id = auth.uid() AND r.accounting_group_id = p_group_id
          )
      END
  );
$$;

CREATE OR REPLACE FUNCTION public.get_budget_usage(p_fiscal_year_id integer)
RETURNS TABLE(accounting_group_id uuid, expenses numeric, pending numeric, income numeric)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'Password change required' USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  WITH processed_subsidy_ids AS (
    SELECT id FROM subsidy_items
    WHERE fiscal_year_id = p_fiscal_year_id
      AND status IN ('approved', 'receipt_received', 'receipt_submitted', 'paid')
      AND deleted_at IS NULL
  ),
  subsidy_related_tx AS (
    SELECT DISTINCT ON (t.subsidy_item_id)
      t.subsidy_item_id, t.accounting_group_id
    FROM transactions t
    WHERE t.fiscal_year_id = p_fiscal_year_id
      AND t.subsidy_item_id IS NOT NULL
      AND t.deleted_at IS NULL
    ORDER BY t.subsidy_item_id, t.created_at ASC
  ),
  tx_rows AS (
    SELECT t.accounting_group_id, t.approval_status::text, t.amount
    FROM transactions t
    WHERE t.fiscal_year_id = p_fiscal_year_id
      AND t.deleted_at IS NULL
      AND t.transaction_kind <> 'transfer'
      AND (t.subsidy_item_id IS NULL OR t.subsidy_item_id NOT IN (SELECT id FROM processed_subsidy_ids))
  ),
  subsidy_expense_rows AS (
    SELECT COALESCE(rt.accounting_group_id, si.accounting_group_id), 'refunded'::text, -si.actual_amount
    FROM subsidy_items si
    LEFT JOIN subsidy_related_tx rt ON rt.subsidy_item_id = si.id
    WHERE si.fiscal_year_id = p_fiscal_year_id
      AND si.status IN ('approved', 'receipt_received', 'receipt_submitted', 'paid')
      AND si.deleted_at IS NULL
      AND COALESCE(si.actual_amount, 0) > 0
  ),
  subsidy_income_rows AS (
    SELECT
      COALESCE(rt.accounting_group_id, si.accounting_group_id),
      CASE WHEN si.status = 'paid' THEN 'refunded' ELSE 'approved' END::text,
      si.approved_amount
    FROM subsidy_items si
    LEFT JOIN subsidy_related_tx rt ON rt.subsidy_item_id = si.id
    WHERE si.fiscal_year_id = p_fiscal_year_id
      AND si.status IN ('approved', 'receipt_received', 'receipt_submitted', 'paid')
      AND si.deleted_at IS NULL
      AND COALESCE(si.approved_amount, 0) > 0
  ),
  all_rows AS (
    SELECT * FROM tx_rows
    UNION ALL
    SELECT * FROM subsidy_expense_rows
    UNION ALL
    SELECT * FROM subsidy_income_rows
  )
  SELECT
    all_rows.accounting_group_id,
    COALESCE(SUM(
      CASE
        WHEN approval_status IN ('refunded', 'receipt_received', 'received') AND amount < 0 THEN ABS(amount)
        ELSE 0
      END
    ), 0)::numeric AS expenses,
    COALESCE(SUM(
      CASE
        WHEN approval_status IN ('pending', 'accepted', 'approved') AND amount < 0 THEN ABS(amount)
        ELSE 0
      END
    ), 0)::numeric AS pending,
    COALESCE(SUM(
      CASE
        WHEN amount > 0 AND approval_status NOT IN ('rejected') THEN amount
        ELSE 0
      END
    ), 0)::numeric AS income
  FROM all_rows
  WHERE all_rows.accounting_group_id IS NOT NULL
  GROUP BY all_rows.accounting_group_id;
END;
$$;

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
AS $$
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

  WITH legs AS (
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
    )
    RETURNING *
  )
  INSERT INTO public.audit_logs (table_name, record_id, action, new_data, changed_by)
  SELECT 'transactions', legs.id, 'INSERT', to_jsonb(legs), v_created_by
  FROM legs;

  RETURN v_transfer_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.soft_delete_member(p_user_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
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
  INSERT INTO public.audit_logs (table_name, record_id, action, old_data, new_data, changed_by)
  VALUES ('profiles', p_user_id, 'SOFT_DELETE', pg_catalog.to_jsonb(v_profile),
    pg_catalog.jsonb_build_object('deleted_at', v_deleted_at), v_actor);
  RETURN p_user_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.soft_delete_subsidy_item(p_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  deleted_id uuid;
BEGIN
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'Password change required' USING ERRCODE = '42501';
  END IF;
  IF NOT public.is_accounting_or_admin() THEN
    RAISE EXCEPTION 'Insufficient privileges to soft-delete a subsidy item'
      USING ERRCODE = '42501';
  END IF;

  UPDATE public.subsidy_items
  SET deleted_at = now()
  WHERE id = p_id AND deleted_at IS NULL
  RETURNING id INTO deleted_id;
  RETURN deleted_id;
END;
$$;
