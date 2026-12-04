BEGIN;

-- Visibility helpers deliberately run as postgres so their role/profile checks
-- do not recurse through the RLS policies they protect.
CREATE OR REPLACE FUNCTION public.is_tier7()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
  SELECT EXISTS (
    SELECT 1
    FROM public.user_roles AS ur
    JOIN public.roles AS r ON r.id = ur.role_id
    WHERE ur.user_id = (SELECT auth.uid())
      AND r.name IN ('仮部員', 'OB', 'OG', 'OB・OG')
  );
$function$;

CREATE OR REPLACE FUNCTION public.is_active_member()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
  SELECT (SELECT auth.uid()) IS NOT NULL
    AND NOT (SELECT public.password_change_pending())
    AND NOT (SELECT public.is_tier7())
    AND EXISTS (
      SELECT 1 FROM public.profiles AS p
      WHERE p.id = (SELECT auth.uid()) AND p.deleted_at IS NULL
    );
$function$;

CREATE OR REPLACE FUNCTION public.is_officer_reader()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
  SELECT (SELECT public.is_active_member())
    AND EXISTS (
      SELECT 1
      FROM public.user_roles AS ur
      JOIN public.roles AS r ON r.id = ur.role_id
      WHERE ur.user_id = (SELECT auth.uid())
        AND (r.type = 'admin' OR r.name IN ('会計', '部長', '副部長'))
    );
$function$;

CREATE OR REPLACE FUNCTION public.can_read_group(p_group_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
  SELECT (SELECT public.is_active_member())
    AND EXISTS (
      SELECT 1
      FROM public.accounting_groups AS g
      WHERE g.id = p_group_id
        AND CASE
          WHEN (SELECT public.is_officer_reader()) THEN true
          WHEN g.type = 'club' THEN false
          WHEN g.type = 'general' OR g.type IS NULL THEN true
          ELSE EXISTS (
            SELECT 1
            FROM public.user_roles AS ur
            JOIN public.roles AS r ON r.id = ur.role_id
            WHERE ur.user_id = (SELECT auth.uid())
              AND r.accounting_group_id = p_group_id
          )
        END
    );
$function$;

CREATE OR REPLACE FUNCTION public.can_read_own_group_metadata(p_group_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
  SELECT (SELECT auth.uid()) IS NOT NULL
    AND NOT (SELECT public.password_change_pending())
    AND (
      EXISTS (
        SELECT 1 FROM public.transactions AS t
        WHERE t.accounting_group_id = p_group_id
          AND t.created_by = (SELECT auth.uid()) AND t.deleted_at IS NULL
      )
      OR EXISTS (
        SELECT 1 FROM public.subsidy_items AS si
        WHERE si.accounting_group_id = p_group_id
          AND si.applicant_id = (SELECT auth.uid()) AND si.deleted_at IS NULL
      )
    );
$function$;

CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
  SELECT NOT (SELECT public.password_change_pending())
    AND NOT (SELECT public.is_tier7())
    AND EXISTS (
      SELECT 1 FROM public.user_roles AS ur
      JOIN public.roles AS r ON r.id = ur.role_id
      WHERE ur.user_id = (SELECT auth.uid()) AND r.type = 'admin'
    );
$function$;

CREATE OR REPLACE FUNCTION public.has_role(role_name text)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
  SELECT NOT (SELECT public.password_change_pending())
    AND NOT (SELECT public.is_tier7())
    AND EXISTS (
      SELECT 1 FROM public.user_roles AS ur
      JOIN public.roles AS r ON r.id = ur.role_id
      WHERE ur.user_id = (SELECT auth.uid()) AND r.name = role_name
    );
$function$;

CREATE OR REPLACE FUNCTION public.is_club_group(p_accounting_group_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
  SELECT NOT (SELECT public.password_change_pending())
    AND EXISTS (
      SELECT 1 FROM public.accounting_groups AS g
      WHERE g.id = p_accounting_group_id AND g.type = 'club'
    );
$function$;

CREATE OR REPLACE FUNCTION public.is_accounting_or_admin()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
  SELECT NOT (SELECT public.is_tier7())
    AND NOT (SELECT public.password_change_pending())
    AND ((SELECT public.is_admin()) OR (SELECT public.has_role('会計')));
$function$;

CREATE OR REPLACE FUNCTION public.can_view_club_ledger()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
  SELECT public.is_officer_reader();
$function$;

CREATE OR REPLACE FUNCTION public.can_file_into_group(p_group_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
  SELECT (SELECT public.is_active_member())
    AND EXISTS (
      SELECT 1 FROM public.accounting_groups AS g
      WHERE g.id = p_group_id
        AND CASE
          WHEN g.type = 'club' THEN (SELECT public.is_accounting_or_admin())
          WHEN (SELECT public.is_officer_reader()) THEN true
          WHEN g.type = 'general' OR g.type IS NULL THEN true
          ELSE EXISTS (
            SELECT 1 FROM public.user_roles AS ur
            JOIN public.roles AS r ON r.id = ur.role_id
            WHERE ur.user_id = (SELECT auth.uid())
              AND r.accounting_group_id = p_group_id
          )
        END
    );
$function$;

CREATE OR REPLACE FUNCTION public.receipt_visibility_path(
  p_value text,
  p_supabase_origin text
)
RETURNS text
LANGUAGE sql IMMUTABLE SECURITY INVOKER SET search_path = ''
AS $function$
  WITH source AS (
    SELECT p_value AS value, p_supabase_origin AS origin
  ), classified AS (
    SELECT value, origin,
      CASE
        WHEN value IS NULL OR origin IS NULL OR value = '' OR position('#' IN value) > 0 THEN NULL
        WHEN pg_catalog.left(value, pg_catalog.char_length(origin || '/storage/v1/object/public/receipts/')) = origin || '/storage/v1/object/public/receipts/'
          OR pg_catalog.left(value, pg_catalog.char_length(origin || '/storage/v1/object/sign/receipts/')) = origin || '/storage/v1/object/sign/receipts/'
          OR pg_catalog.left(value, pg_catalog.char_length(origin || '/storage/v1/object/authenticated/receipts/')) = origin || '/storage/v1/object/authenticated/receipts/'
          THEN true
        WHEN value ~ '^[A-Za-z][A-Za-z0-9+.-]*:' OR value LIKE '//%' THEN NULL
        WHEN position('?' IN value) > 0 THEN NULL
        ELSE false
      END AS is_absolute
    FROM source
  ), extracted AS (
    SELECT value, is_absolute,
      CASE
        WHEN is_absolute IS NULL THEN NULL
        WHEN is_absolute IS FALSE THEN value
        WHEN pg_catalog.left(value, pg_catalog.char_length(origin || '/storage/v1/object/public/receipts/')) = origin || '/storage/v1/object/public/receipts/'
          THEN pg_catalog.substr(pg_catalog.split_part(value, '?', 1), pg_catalog.char_length(origin || '/storage/v1/object/public/receipts/') + 1)
        WHEN pg_catalog.left(value, pg_catalog.char_length(origin || '/storage/v1/object/sign/receipts/')) = origin || '/storage/v1/object/sign/receipts/'
          THEN pg_catalog.substr(pg_catalog.split_part(value, '?', 1), pg_catalog.char_length(origin || '/storage/v1/object/sign/receipts/') + 1)
        WHEN pg_catalog.left(value, pg_catalog.char_length(origin || '/storage/v1/object/authenticated/receipts/')) = origin || '/storage/v1/object/authenticated/receipts/'
          THEN pg_catalog.substr(pg_catalog.split_part(value, '?', 1), pg_catalog.char_length(origin || '/storage/v1/object/authenticated/receipts/') + 1)
      END AS raw_path
    FROM classified
  ), validated AS (
    SELECT raw_path, is_absolute
    FROM extracted
    WHERE raw_path IS NOT NULL
      AND (
        (is_absolute IS FALSE AND raw_path ~ '^[A-Za-z0-9._/-]+$')
        OR (is_absolute IS TRUE AND raw_path ~* '^(?:[A-Za-z0-9._/-]|%(?:0[1-9a-f]|[1-9a-f][0-9a-f]))+$')
      )
  ), pieces AS (
    SELECT v.is_absolute, m.parts[1] AS piece, m.ordinality
    FROM validated AS v
    CROSS JOIN LATERAL pg_catalog.regexp_matches(
      v.raw_path, '(%[[:xdigit:]]{2}|[^%])', 'g'
    ) WITH ORDINALITY AS m(parts, ordinality)
  ), assembled AS (
    SELECT is_absolute,
      pg_catalog.string_agg(
        CASE WHEN pg_catalog.left(piece, 1) = '%'
          THEN pg_catalog.chr(('x' || pg_catalog.substr(piece, 2, 2))::bit(8)::integer)
          ELSE piece END,
        '' ORDER BY ordinality
      ) AS path
    FROM pieces
    GROUP BY is_absolute
  )
  SELECT path
  FROM assembled
  WHERE path ~ '^[A-Za-z0-9._/-]+$'
    AND path !~ '(^/|/$|//|(^|/)\.\.?(/|$))';
$function$;

CREATE OR REPLACE FUNCTION public.can_read_receipt(
  p_path text,
  p_supabase_origin text
)
RETURNS boolean
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = ''
AS $function$
  SELECT p_path IS NOT NULL
    AND p_supabase_origin IS NOT NULL
    AND (
      EXISTS (
        SELECT 1 FROM public.transactions AS t
        WHERE t.deleted_at IS NULL
          AND public.receipt_visibility_path(t.receipt_url, p_supabase_origin) = p_path
      )
      OR EXISTS (
        SELECT 1 FROM public.subsidy_items AS si
        WHERE si.deleted_at IS NULL
          AND (
            public.receipt_visibility_path(si.receipt_url, p_supabase_origin) = p_path
            OR public.receipt_visibility_path(si.evidence_url, p_supabase_origin) = p_path
          )
      )
    );
$function$;

ALTER FUNCTION public.is_tier7() OWNER TO postgres;
ALTER FUNCTION public.is_active_member() OWNER TO postgres;
ALTER FUNCTION public.is_officer_reader() OWNER TO postgres;
ALTER FUNCTION public.can_read_group(uuid) OWNER TO postgres;
ALTER FUNCTION public.can_read_own_group_metadata(uuid) OWNER TO postgres;
ALTER FUNCTION public.is_admin() OWNER TO postgres;
ALTER FUNCTION public.has_role(text) OWNER TO postgres;
ALTER FUNCTION public.is_club_group(uuid) OWNER TO postgres;
ALTER FUNCTION public.is_accounting_or_admin() OWNER TO postgres;
ALTER FUNCTION public.can_view_club_ledger() OWNER TO postgres;
ALTER FUNCTION public.can_file_into_group(uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.is_tier7(), public.is_active_member(),
  public.is_officer_reader(), public.can_read_group(uuid),
  public.can_read_own_group_metadata(uuid), public.is_admin(),
  public.has_role(text), public.is_club_group(uuid),
  public.is_accounting_or_admin(), public.can_view_club_ledger(),
  public.can_file_into_group(uuid), public.can_read_receipt(text, text),
  public.receipt_visibility_path(text, text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_tier7(), public.is_active_member(),
  public.is_officer_reader(), public.can_read_group(uuid),
  public.can_read_own_group_metadata(uuid), public.is_admin(),
  public.has_role(text), public.is_club_group(uuid),
  public.is_accounting_or_admin(), public.can_view_club_ledger(),
  public.can_file_into_group(uuid), public.can_read_receipt(text, text),
  public.receipt_visibility_path(text, text)
  TO authenticated;

-- Transactions: preserve the admin FOR ALL deleted-row access while placing an
-- unavoidable restrictive boundary around every SELECT and write policy.
DROP POLICY IF EXISTS transactions_select_non_deleted ON public.transactions;
CREATE POLICY transactions_select_non_deleted ON public.transactions
  FOR SELECT TO authenticated
  USING (deleted_at IS NULL AND (
    created_by = (SELECT auth.uid()) OR public.can_read_group(accounting_group_id)
  ));
CREATE POLICY visibility_transactions_select ON public.transactions
  AS RESTRICTIVE FOR SELECT TO authenticated
  USING (CASE WHEN (SELECT public.is_tier7()) THEN
    deleted_at IS NULL AND created_by = (SELECT auth.uid())
  ELSE (SELECT public.is_active_member()) AND (
    (SELECT public.is_admin()) OR (deleted_at IS NULL AND (
      created_by = (SELECT auth.uid()) OR public.can_read_group(accounting_group_id)
    ))
  ) END);
CREATE POLICY tier7_transactions_insert ON public.transactions
  AS RESTRICTIVE FOR INSERT TO authenticated WITH CHECK (public.is_active_member());
CREATE POLICY tier7_transactions_update ON public.transactions
  AS RESTRICTIVE FOR UPDATE TO authenticated
  USING (public.is_active_member()) WITH CHECK (public.is_active_member());
CREATE POLICY tier7_transactions_delete ON public.transactions
  AS RESTRICTIVE FOR DELETE TO authenticated USING (public.is_active_member());

-- Subsidies: non-admin readers never gain access to deleted rows.
DROP POLICY IF EXISTS subsidy_items_select_non_deleted ON public.subsidy_items;
CREATE POLICY subsidy_items_select_non_deleted ON public.subsidy_items
  FOR SELECT TO authenticated
  USING (deleted_at IS NULL AND (
    applicant_id = (SELECT auth.uid()) OR public.can_read_group(accounting_group_id)
    OR public.is_accounting_or_admin()
  ));
CREATE POLICY visibility_subsidy_items_select ON public.subsidy_items
  AS RESTRICTIVE FOR SELECT TO authenticated
  USING (CASE WHEN (SELECT public.is_tier7()) THEN
    deleted_at IS NULL AND applicant_id = (SELECT auth.uid())
  ELSE (SELECT public.is_active_member()) AND (
    (SELECT public.is_admin()) OR (deleted_at IS NULL AND (
      applicant_id = (SELECT auth.uid()) OR public.can_read_group(accounting_group_id)
      OR public.is_accounting_or_admin()
    ))
  ) END);
CREATE POLICY tier7_subsidy_items_insert ON public.subsidy_items
  AS RESTRICTIVE FOR INSERT TO authenticated WITH CHECK (public.is_active_member());
CREATE POLICY tier7_subsidy_items_update ON public.subsidy_items
  AS RESTRICTIVE FOR UPDATE TO authenticated
  USING (public.is_active_member()) WITH CHECK (public.is_active_member());
CREATE POLICY tier7_subsidy_items_delete ON public.subsidy_items
  AS RESTRICTIVE FOR DELETE TO authenticated USING (public.is_active_member());

-- Profiles and role assignments retain their own-row read, but Tier 7 cannot
-- use a retained administrative assignment to inspect peers or edit directory data.
DROP POLICY IF EXISTS profiles_select_authenticated ON public.profiles;
CREATE POLICY profiles_select_authenticated ON public.profiles
  FOR SELECT TO authenticated USING (id = (SELECT auth.uid()) OR public.is_active_member());
CREATE POLICY visibility_profiles_select ON public.profiles
  AS RESTRICTIVE FOR SELECT TO authenticated
  USING ((SELECT auth.uid()) IS NOT NULL AND (id = (SELECT auth.uid()) OR public.is_active_member()));
CREATE POLICY visibility_profiles_insert ON public.profiles
  AS RESTRICTIVE FOR INSERT TO authenticated WITH CHECK (public.is_active_member());
CREATE POLICY visibility_profiles_update ON public.profiles
  AS RESTRICTIVE FOR UPDATE TO authenticated
  USING (public.is_active_member()) WITH CHECK (public.is_active_member());
CREATE POLICY visibility_profiles_delete ON public.profiles
  AS RESTRICTIVE FOR DELETE TO authenticated USING (public.is_active_member());

DROP POLICY IF EXISTS user_roles_select_authenticated ON public.user_roles;
CREATE POLICY user_roles_select_authenticated ON public.user_roles
  FOR SELECT TO authenticated USING (user_id = (SELECT auth.uid()) OR public.is_active_member());
CREATE POLICY visibility_user_roles_select ON public.user_roles
  AS RESTRICTIVE FOR SELECT TO authenticated
  USING ((SELECT auth.uid()) IS NOT NULL AND (user_id = (SELECT auth.uid()) OR public.is_active_member()));
CREATE POLICY visibility_user_roles_insert ON public.user_roles
  AS RESTRICTIVE FOR INSERT TO authenticated WITH CHECK (public.is_active_member());
CREATE POLICY visibility_user_roles_update ON public.user_roles
  AS RESTRICTIVE FOR UPDATE TO authenticated
  USING (public.is_active_member()) WITH CHECK (public.is_active_member());
CREATE POLICY visibility_user_roles_delete ON public.user_roles
  AS RESTRICTIVE FOR DELETE TO authenticated USING (public.is_active_member());

-- Accounting-group metadata is visible for a readable ledger or to label the
-- caller's own live applications, including after a group assignment is removed.
DROP POLICY IF EXISTS "Allow authenticated read access" ON public.accounting_groups;
DROP POLICY IF EXISTS accounting_groups_select_authenticated ON public.accounting_groups;
CREATE POLICY accounting_groups_select_visible ON public.accounting_groups
  FOR SELECT TO authenticated
  USING (public.can_read_group(id) OR public.can_read_own_group_metadata(id));
CREATE POLICY visibility_accounting_groups_select ON public.accounting_groups
  AS RESTRICTIVE FOR SELECT TO authenticated
  USING (public.can_read_group(id) OR public.can_read_own_group_metadata(id));
CREATE POLICY visibility_accounting_groups_insert ON public.accounting_groups
  AS RESTRICTIVE FOR INSERT TO authenticated WITH CHECK (public.is_active_member());
CREATE POLICY visibility_accounting_groups_update ON public.accounting_groups
  AS RESTRICTIVE FOR UPDATE TO authenticated
  USING (public.is_active_member()) WITH CHECK (public.is_active_member());
CREATE POLICY visibility_accounting_groups_delete ON public.accounting_groups
  AS RESTRICTIVE FOR DELETE TO authenticated USING (public.is_active_member());

DROP POLICY IF EXISTS budgets_select_authenticated ON public.budgets;
CREATE POLICY budgets_select_authenticated ON public.budgets
  FOR SELECT TO authenticated USING (public.can_read_group(accounting_group_id));
CREATE POLICY visibility_budgets_select ON public.budgets
  AS RESTRICTIVE FOR SELECT TO authenticated USING (public.can_read_group(accounting_group_id));
CREATE POLICY visibility_budgets_insert ON public.budgets
  AS RESTRICTIVE FOR INSERT TO authenticated WITH CHECK (public.is_active_member());
CREATE POLICY visibility_budgets_update ON public.budgets
  AS RESTRICTIVE FOR UPDATE TO authenticated
  USING (public.is_active_member()) WITH CHECK (public.is_active_member());
CREATE POLICY visibility_budgets_delete ON public.budgets
  AS RESTRICTIVE FOR DELETE TO authenticated USING (public.is_active_member());

-- Fiscal-year calendar metadata remains readable to pending-password compliant
-- Tier 7 users. Only writes receive the active-member boundary.
CREATE POLICY visibility_fiscal_years_insert ON public.fiscal_years
  AS RESTRICTIVE FOR INSERT TO authenticated WITH CHECK (public.is_active_member());
CREATE POLICY visibility_fiscal_years_update ON public.fiscal_years
  AS RESTRICTIVE FOR UPDATE TO authenticated
  USING (public.is_active_member()) WITH CHECK (public.is_active_member());
CREATE POLICY visibility_fiscal_years_delete ON public.fiscal_years
  AS RESTRICTIVE FOR DELETE TO authenticated USING (public.is_active_member());

CREATE POLICY visibility_roles_select ON public.roles
  AS RESTRICTIVE FOR SELECT TO authenticated
  USING (public.is_active_member() OR EXISTS (
    SELECT 1 FROM public.user_roles AS ur
    WHERE ur.user_id = (SELECT auth.uid()) AND ur.role_id = roles.id
  ));
CREATE POLICY visibility_roles_insert ON public.roles
  AS RESTRICTIVE FOR INSERT TO authenticated WITH CHECK (public.is_active_member());
CREATE POLICY visibility_roles_update ON public.roles
  AS RESTRICTIVE FOR UPDATE TO authenticated
  USING (public.is_active_member()) WITH CHECK (public.is_active_member());
CREATE POLICY visibility_roles_delete ON public.roles
  AS RESTRICTIVE FOR DELETE TO authenticated USING (public.is_active_member());

CREATE POLICY visibility_financial_accounts_all ON public.financial_accounts
  AS RESTRICTIVE FOR ALL TO authenticated
  USING (public.is_active_member()) WITH CHECK (public.is_active_member());
CREATE POLICY visibility_audit_logs_all ON public.audit_logs
  AS RESTRICTIVE FOR ALL TO authenticated
  USING (public.is_active_member()) WITH CHECK (public.is_active_member());
CREATE POLICY visibility_system_config_insert ON public.system_config
  AS RESTRICTIVE FOR INSERT TO authenticated WITH CHECK (public.is_active_member());
CREATE POLICY visibility_system_config_update ON public.system_config
  AS RESTRICTIVE FOR UPDATE TO authenticated
  USING (public.is_active_member()) WITH CHECK (public.is_active_member());
CREATE POLICY visibility_system_config_delete ON public.system_config
  AS RESTRICTIVE FOR DELETE TO authenticated USING (public.is_active_member());

-- Keep get_budget_usage definer-based, but deny callers without an active
-- non-Tier-7 identity and only return aggregates for groups they can read.
CREATE OR REPLACE FUNCTION public.get_budget_usage(p_fiscal_year_id integer)
RETURNS TABLE(accounting_group_id uuid, expenses numeric, pending numeric, income numeric)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Budget visibility permission required' USING ERRCODE = '42501';
  END IF;
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'Password change required' USING ERRCODE = '42501';
  END IF;
  IF public.is_tier7() THEN
    RAISE EXCEPTION 'Tier 7 users cannot read budget aggregates' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  WITH processed_subsidy_ids AS (
    SELECT si.id FROM public.subsidy_items AS si
    WHERE si.fiscal_year_id = p_fiscal_year_id
      AND si.status IN ('approved', 'receipt_received', 'receipt_submitted', 'paid')
      AND si.deleted_at IS NULL
  ), subsidy_related_tx AS (
    SELECT DISTINCT ON (t.subsidy_item_id) t.subsidy_item_id, t.accounting_group_id
    FROM public.transactions AS t
    WHERE t.fiscal_year_id = p_fiscal_year_id AND t.subsidy_item_id IS NOT NULL
      AND t.deleted_at IS NULL
    ORDER BY t.subsidy_item_id, t.created_at ASC
  ), tx_rows AS (
    SELECT t.accounting_group_id, t.approval_status::text AS approval_status, t.amount
    FROM public.transactions AS t
    WHERE t.fiscal_year_id = p_fiscal_year_id AND t.deleted_at IS NULL
      AND t.transaction_kind <> 'transfer'
      AND (t.subsidy_item_id IS NULL OR t.subsidy_item_id NOT IN (SELECT id FROM processed_subsidy_ids))
  ), subsidy_expense_rows AS (
    SELECT COALESCE(rt.accounting_group_id, si.accounting_group_id) AS accounting_group_id,
      'refunded'::text AS approval_status, -si.actual_amount AS amount
    FROM public.subsidy_items AS si LEFT JOIN subsidy_related_tx AS rt ON rt.subsidy_item_id = si.id
    WHERE si.fiscal_year_id = p_fiscal_year_id
      AND si.status IN ('approved', 'receipt_received', 'receipt_submitted', 'paid')
      AND si.deleted_at IS NULL AND COALESCE(si.actual_amount, 0) > 0
  ), subsidy_income_rows AS (
    SELECT COALESCE(rt.accounting_group_id, si.accounting_group_id) AS accounting_group_id,
      CASE WHEN si.status = 'paid' THEN 'refunded' ELSE 'approved' END::text AS approval_status,
      si.approved_amount AS amount
    FROM public.subsidy_items AS si LEFT JOIN subsidy_related_tx AS rt ON rt.subsidy_item_id = si.id
    WHERE si.fiscal_year_id = p_fiscal_year_id
      AND si.status IN ('approved', 'receipt_received', 'receipt_submitted', 'paid')
      AND si.deleted_at IS NULL AND COALESCE(si.approved_amount, 0) > 0
  ), all_rows AS (
    SELECT * FROM tx_rows UNION ALL
    SELECT * FROM subsidy_expense_rows UNION ALL
    SELECT * FROM subsidy_income_rows
  )
  SELECT ar.accounting_group_id,
    COALESCE(SUM(CASE WHEN ar.approval_status IN ('refunded', 'receipt_received', 'received') AND ar.amount < 0 THEN ABS(ar.amount) ELSE 0 END), 0)::numeric,
    COALESCE(SUM(CASE WHEN ar.approval_status IN ('pending', 'accepted', 'approved') AND ar.amount < 0 THEN ABS(ar.amount) ELSE 0 END), 0)::numeric,
    COALESCE(SUM(CASE WHEN ar.amount > 0 AND ar.approval_status NOT IN ('rejected') THEN ar.amount ELSE 0 END), 0)::numeric
  FROM all_rows AS ar
  WHERE ar.accounting_group_id IS NOT NULL
    AND public.can_read_group(ar.accounting_group_id)
  GROUP BY ar.accounting_group_id;
END;
$function$;
ALTER FUNCTION public.get_budget_usage(integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_budget_usage(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_budget_usage(integer) TO authenticated;

-- Insert fail-closed Tier 7 guards into the latest existing definer mutation
-- definitions, preserving their signatures, ACLs, validation, and audit logic.
DO $guard$
DECLARE
  v_signature text;
  v_function oid;
  v_definition text;
  v_original text;
  v_guard text := E'\nBEGIN\n  IF public.password_change_pending() THEN\n    RAISE EXCEPTION ''Password change required'' USING ERRCODE = ''42501'';\n  END IF;\n  IF auth.uid() IS NOT NULL AND public.is_tier7() THEN\n    RAISE EXCEPTION ''Tier 7 users cannot perform financial or administrative mutations'' USING ERRCODE = ''42501'';\n  END IF;\n';
  v_signatures text[] := ARRAY[
    'public.create_transfer(date,integer,uuid,uuid,text,text,text,uuid)',
    'public.soft_delete_subsidy_item(uuid)',
    'public.update_own_subsidy_item(uuid,public.subsidy_status,jsonb)',
    'public.initialize_member(uuid,text,text,integer)',
    'public.update_member(uuid,text,text,integer,uuid[])',
    'public.retire_member(uuid)',
    'public.soft_delete_member(uuid)',
    'public.upsert_budget(uuid,integer,integer,integer)',
    'public.create_fiscal_year_budgets(integer,jsonb)',
    'public.toggle_accounting_group_active(uuid,boolean)',
    'public.delete_group_year_data(uuid,integer)',
    'public.create_accounting_group(text,text,integer,integer,integer)',
    'public.audit_member_password_reset_request(uuid)'
  ];
BEGIN
  FOREACH v_signature IN ARRAY v_signatures LOOP
    v_function := pg_catalog.to_regprocedure(v_signature);
    IF v_function IS NULL THEN
      RAISE EXCEPTION 'Required mutation function is missing: %', v_signature;
    END IF;
    v_definition := pg_catalog.pg_get_functiondef(v_function);
    IF pg_catalog.strpos(v_definition, 'public.is_tier7()') > 0 THEN
      CONTINUE;
    END IF;
    v_original := v_definition;
    v_definition := pg_catalog.regexp_replace(v_definition, E'BEGIN\\r?\\n', v_guard, '');
    IF v_definition = v_original THEN
      RAISE EXCEPTION 'Could not locate function body for %', v_signature;
    END IF;
    EXECUTE v_definition;
  END LOOP;
END;
$guard$;

COMMIT;
