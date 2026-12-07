BEGIN;

ALTER TABLE public.subsidy_items
  ADD COLUMN version integer NOT NULL DEFAULT 1
    CONSTRAINT subsidy_items_version_positive CHECK (version > 0);

COMMENT ON COLUMN public.subsidy_items.version IS
  'Optimistic concurrency version. Incremented by the database for every substantive subsidy item update.';

CREATE FUNCTION private.guard_and_bump_subsidy_item_version()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.version IS DISTINCT FROM 1 THEN
      RAISE EXCEPTION 'subsidy_version_managed_by_database'
        USING ERRCODE = '42501';
    END IF;
    NEW.version := 1;
    RETURN NEW;
  END IF;

  IF NEW.version IS DISTINCT FROM OLD.version THEN
    RAISE EXCEPTION 'subsidy_version_managed_by_database'
      USING ERRCODE = '42501';
  END IF;

  IF (pg_catalog.to_jsonb(NEW) - 'version' - 'updated_at')
      IS DISTINCT FROM
     (pg_catalog.to_jsonb(OLD) - 'version' - 'updated_at') THEN
    NEW.version := OLD.version + 1;
  ELSE
    NEW.version := OLD.version;
  END IF;

  RETURN NEW;
END;
$$;

ALTER FUNCTION private.guard_and_bump_subsidy_item_version() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.guard_and_bump_subsidy_item_version()
  FROM PUBLIC, anon, authenticated, service_role;

-- PostgreSQL orders same-kind triggers by name. This runs after the applicant,
-- receipt-cleanup and PR4 guards, so their existing allowlists see the caller's
-- version unchanged before the database computes its value.
CREATE TRIGGER zz_subsidy_items_version
  BEFORE INSERT OR UPDATE ON public.subsidy_items
  FOR EACH ROW
  EXECUTE FUNCTION private.guard_and_bump_subsidy_item_version();

CREATE FUNCTION private.classify_subsidy_status(
  p_id uuid,
  p_ledger_mode text,
  p_from public.subsidy_status,
  p_to public.subsidy_status,
  p_version integer,
  p_filing_locked boolean,
  p_receipt_url text,
  p_actual_amount integer,
  p_approved_amount integer,
  p_requested_approved_amount integer,
  p_reason text,
  p_is_past_year boolean,
  p_is_admin boolean
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_class text;
  v_reason_required boolean := false;
  v_effective_approved_amount integer := p_approved_amount;
  v_blockers jsonb := '[]'::jsonb;
  v_warnings jsonb := '[]'::jsonb;
  v_effects jsonb;
  v_has_receipt boolean := NULLIF(pg_catalog.btrim(COALESCE(p_receipt_url, '')), '') IS NOT NULL;
  v_has_actual boolean := COALESCE(p_actual_amount, 0) > 0;
  v_is_noop boolean := p_from = p_to;
  v_is_real_change boolean := p_from IS DISTINCT FROM p_to;
  v_legacy_ledger_may_change boolean := false;
  v_missing_receipt_step boolean := false;
  v_missing_receipt_evidence boolean := false;
  v_evidence_consult boolean := false;
BEGIN
  IF p_requested_approved_amount IS NOT NULL THEN
    v_effective_approved_amount := p_requested_approved_amount;
  END IF;

  IF v_is_noop THEN
    v_class := 'allow';
  ELSIF p_to = 'rejected' AND p_from <> 'accounting_received' THEN
    v_class := 'forbidden';
  ELSIF p_ledger_mode = 'linked' THEN
    v_class := 'consult';
  ELSIF p_from = 'paid' OR p_to = 'paid' THEN
    IF p_from = 'receipt_submitted' AND p_to = 'paid' THEN
      v_class := 'allow';
    ELSE
      v_class := 'consult';
    END IF;
  ELSE
    v_class := CASE
      WHEN (p_from, p_to) IN (
        ('pending'::public.subsidy_status, 'accounting_received'::public.subsidy_status),
        ('accounting_received'::public.subsidy_status, 'application_in_progress'::public.subsidy_status),
        ('accounting_received'::public.subsidy_status, 'rejected'::public.subsidy_status),
        ('application_in_progress'::public.subsidy_status, 'application_rejected'::public.subsidy_status),
        ('application_in_progress'::public.subsidy_status, 'approved'::public.subsidy_status),
        ('approved'::public.subsidy_status, 'receipt_received'::public.subsidy_status),
        ('approved'::public.subsidy_status, 'unexecuted'::public.subsidy_status),
        ('receipt_received'::public.subsidy_status, 'receipt_submitted'::public.subsidy_status),
        ('receipt_received'::public.subsidy_status, 'unexecuted'::public.subsidy_status)
      ) THEN 'allow'
      ELSE 'warn'
    END;
  END IF;

  IF v_is_real_change AND p_ledger_mode = 'legacy_virtual'
    AND p_to IN ('receipt_received', 'receipt_submitted') THEN
    v_missing_receipt_step := NOT (
      (p_from = 'approved' AND p_to = 'receipt_received')
      OR (p_from = 'receipt_received' AND p_to = 'receipt_submitted')
    );
    v_missing_receipt_evidence := NOT v_has_receipt OR NOT v_has_actual;
    v_evidence_consult := v_class NOT IN ('consult', 'forbidden')
      AND v_missing_receipt_step AND v_missing_receipt_evidence;
    IF v_evidence_consult THEN
      v_class := 'consult';
    END IF;
  END IF;

  IF v_is_real_change AND v_class NOT IN ('consult', 'forbidden') THEN
    v_reason_required := v_class = 'warn'
      OR p_to = 'unexecuted'
      OR (p_from = 'accounting_received' AND p_to = 'rejected')
      OR (p_from = 'application_in_progress' AND p_to = 'application_rejected')
      OR (p_is_past_year AND p_is_admin);
  END IF;

  IF NOT v_is_noop AND p_ledger_mode = 'linked' AND v_class = 'consult' THEN
    v_blockers := v_blockers || pg_catalog.jsonb_build_array(
      pg_catalog.jsonb_build_object('code', 'linked_lifecycle_not_available', 'field', NULL)
    );
  ELSIF v_class = 'forbidden' THEN
    v_blockers := v_blockers || pg_catalog.jsonb_build_array(
      pg_catalog.jsonb_build_object('code', 'subsidy_rejected_from_invalid', 'field', NULL)
    );
  ELSIF v_class = 'consult' THEN
    v_blockers := v_blockers || pg_catalog.jsonb_build_array(
      pg_catalog.jsonb_build_object('code', 'subsidy_transition_consult_required', 'field', NULL)
    );
  END IF;

  IF (v_class NOT IN ('consult', 'forbidden') OR v_evidence_consult) AND v_is_real_change THEN
    IF p_to = 'approved' AND v_effective_approved_amount IS NULL THEN
      v_blockers := v_blockers || pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object('code', 'subsidy_approved_amount_required', 'field', 'approved_amount')
      );
    END IF;

    IF p_to IN ('receipt_received', 'receipt_submitted') THEN
      IF NOT v_has_receipt THEN
        v_blockers := v_blockers || pg_catalog.jsonb_build_array(
          pg_catalog.jsonb_build_object('code', 'subsidy_receipt_required', 'field', 'receipt_url')
        );
      END IF;
      IF NOT v_has_actual THEN
        v_blockers := v_blockers || pg_catalog.jsonb_build_array(
          pg_catalog.jsonb_build_object('code', 'subsidy_actual_amount_required', 'field', 'actual_amount')
        );
      END IF;
    END IF;

    IF v_reason_required AND NULLIF(pg_catalog.btrim(COALESCE(p_reason, '')), '') IS NULL THEN
      v_blockers := v_blockers || pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object('code', 'subsidy_reason_required', 'field', 'reason')
      );
    END IF;
  END IF;

  IF v_is_real_change THEN
    v_legacy_ledger_may_change := p_ledger_mode = 'legacy_virtual'
      AND (p_from IN ('approved', 'receipt_received', 'receipt_submitted', 'paid')
        OR p_to IN ('approved', 'receipt_received', 'receipt_submitted', 'paid'));
    v_warnings := v_warnings || pg_catalog.jsonb_build_array('legacy_ledger_recalculated');
    IF p_from IN ('approved', 'receipt_received', 'receipt_submitted', 'paid')
      AND p_to NOT IN ('approved', 'receipt_received', 'receipt_submitted', 'paid') THEN
      v_warnings := v_warnings || pg_catalog.jsonb_build_array('legacy_subsidy_income_removed');
      IF p_from IN ('receipt_received', 'receipt_submitted', 'paid') THEN
        v_warnings := v_warnings || pg_catalog.jsonb_build_array('legacy_expense_may_disappear');
      END IF;
    END IF;
    IF p_to = 'paid' THEN
      v_warnings := v_warnings || pg_catalog.jsonb_build_array('transactions_preserved');
    END IF;
    IF p_to = 'pending' OR p_to = 'accounting_received' OR p_to = 'application_in_progress'
      OR p_to = 'application_rejected' THEN
      v_warnings := v_warnings || pg_catalog.jsonb_build_array('reopen_item');
    END IF;
  END IF;

  v_effects := pg_catalog.jsonb_build_object(
    'transactions', 'unchanged',
    'amount_fields', 'preserved',
    'receipt_fields', 'preserved',
    'filing_locked_before', p_filing_locked,
    'filing_locked_after', p_filing_locked,
    'legacy_ledger_may_change', v_legacy_ledger_may_change
  );

  RETURN pg_catalog.jsonb_build_object(
    'schema_version', 1,
    'id', p_id,
    'ledger_mode', p_ledger_mode,
    'from', p_from,
    'to', p_to,
    'version', p_version,
    'result_version', p_version + CASE WHEN v_class IN ('allow', 'warn') AND v_is_real_change AND pg_catalog.jsonb_array_length(v_blockers) = 0 THEN 1 ELSE 0 END,
    'class', v_class,
    'can_execute', v_class IN ('allow', 'warn') AND pg_catalog.jsonb_array_length(v_blockers) = 0,
    'dry_run', true,
    'applied', false,
    'idempotent', v_is_noop,
    'reason_required', v_reason_required,
    'effective_approved_amount', v_effective_approved_amount,
    'effects', v_effects,
    'warnings', v_warnings,
    'blockers', v_blockers
  );
END;
$$;

CREATE FUNCTION public.set_subsidy_status(
  p_id uuid,
  p_expected_from public.subsidy_status,
  p_expected_version integer,
  p_to public.subsidy_status,
  p_reason text DEFAULT NULL,
  p_approved_amount integer DEFAULT NULL,
  p_dry_run boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_item public.subsidy_items%ROWTYPE;
  v_is_admin boolean;
  v_is_accounting boolean;
  v_is_current_year boolean;
  v_reason text;
  v_result jsonb;
  v_operation_id uuid;
  v_new_version integer;
  v_class text;
  v_warnings jsonb;
  v_first_blocker jsonb;
BEGIN
  IF p_id IS NULL OR p_expected_from IS NULL OR p_expected_version IS NULL
    OR p_to IS NULL OR p_dry_run IS NULL OR p_expected_version <= 0 THEN
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END IF;

  v_reason := NULLIF(pg_catalog.btrim(COALESCE(p_reason, '')), '');
  IF pg_catalog.char_length(COALESCE(v_reason, '')) > 1000
    OR (p_approved_amount IS NOT NULL AND p_approved_amount < 0)
    OR (p_approved_amount IS NOT NULL AND p_to <> 'approved') THEN
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END IF;

  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'subsidy_auth_required' USING ERRCODE = '42501';
  END IF;
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'subsidy_password_change_required' USING ERRCODE = '42501';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles AS profile
    WHERE profile.id = v_actor AND profile.deleted_at IS NULL
  ) OR public.is_tier7() THEN
    RAISE EXCEPTION 'subsidy_status_permission_denied' USING ERRCODE = '42501';
  END IF;

  v_is_admin := public.is_admin();
  v_is_accounting := public.has_role('会計');
  IF NOT (v_is_admin OR v_is_accounting) THEN
    RAISE EXCEPTION 'subsidy_status_permission_denied' USING ERRCODE = '42501';
  END IF;

  SELECT item.* INTO v_item
  FROM public.subsidy_items AS item
  WHERE item.id = p_id AND item.deleted_at IS NULL
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'subsidy_item_not_found' USING ERRCODE = 'P0002';
  END IF;

  IF NOT public.can_file_into_group(v_item.accounting_group_id) THEN
    RAISE EXCEPTION 'subsidy_group_filing_denied' USING ERRCODE = '42501';
  END IF;

  SELECT fiscal_year.is_current IS TRUE INTO v_is_current_year
  FROM public.fiscal_years AS fiscal_year
  WHERE fiscal_year.year = v_item.fiscal_year_id;
  v_is_current_year := COALESCE(v_is_current_year, false);

  IF NOT v_is_admin AND NOT v_is_current_year THEN
    RAISE EXCEPTION 'subsidy_past_year_denied' USING ERRCODE = '42501';
  END IF;

  IF v_item.status IS DISTINCT FROM p_expected_from
    OR v_item.version IS DISTINCT FROM p_expected_version THEN
    RAISE EXCEPTION 'subsidy_status_conflict' USING ERRCODE = '55000';
  END IF;

  IF p_to = 'approved' AND p_approved_amount IS NOT NULL AND p_to = v_item.status THEN
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END IF;

  v_result := private.classify_subsidy_status(
    v_item.id,
    v_item.ledger_mode,
    v_item.status,
    p_to,
    v_item.version,
    v_item.filing_locked,
    v_item.receipt_url,
    v_item.actual_amount,
    v_item.approved_amount,
    p_approved_amount,
    v_reason,
    NOT v_is_current_year,
    v_is_admin
  );

  IF COALESCE((v_result ->> 'can_execute')::boolean, false) IS FALSE THEN
    IF p_dry_run THEN
      RETURN v_result;
    END IF;

    v_first_blocker := v_result -> 'blockers' -> 0;
    IF v_first_blocker IS NULL THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
    CASE v_first_blocker ->> 'code'
      WHEN 'linked_lifecycle_not_available' THEN
        RAISE EXCEPTION 'linked_lifecycle_not_available' USING ERRCODE = '42501';
      WHEN 'subsidy_rejected_from_invalid' THEN
        RAISE EXCEPTION 'subsidy_rejected_from_invalid' USING ERRCODE = '42501';
      WHEN 'subsidy_transition_consult_required' THEN
        RAISE EXCEPTION 'subsidy_transition_consult_required' USING ERRCODE = '42501';
      WHEN 'subsidy_approved_amount_required' THEN
        RAISE EXCEPTION 'subsidy_approved_amount_required' USING ERRCODE = '22023';
      WHEN 'subsidy_receipt_required' THEN
        RAISE EXCEPTION 'subsidy_receipt_required' USING ERRCODE = '22023';
      WHEN 'subsidy_actual_amount_required' THEN
        RAISE EXCEPTION 'subsidy_actual_amount_required' USING ERRCODE = '22023';
      WHEN 'subsidy_reason_required' THEN
        RAISE EXCEPTION 'subsidy_reason_required' USING ERRCODE = '22023';
      ELSE
        RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END CASE;
  END IF;

  IF (v_result ->> 'idempotent')::boolean THEN
    RETURN pg_catalog.jsonb_set(v_result, '{dry_run}', pg_catalog.to_jsonb(p_dry_run), true);
  END IF;

  IF p_dry_run THEN
    RETURN v_result;
  END IF;

  UPDATE public.subsidy_items AS item
  SET status = p_to,
      approved_amount = CASE
        WHEN p_to = 'approved' AND p_approved_amount IS NOT NULL THEN p_approved_amount
        ELSE item.approved_amount
      END,
      updated_at = pg_catalog.now()
  WHERE item.id = p_id
  RETURNING item.version INTO v_new_version;

  v_operation_id := pg_catalog.gen_random_uuid();
  v_class := v_result ->> 'class';
  v_warnings := v_result -> 'warnings';

  INSERT INTO public.audit_logs (
    table_name, record_id, action, old_data, new_data, changed_by,
    source, actor_kind, operation_id
  ) VALUES (
    'subsidy_items', p_id, 'UPDATE',
    pg_catalog.jsonb_build_object(
      'status', v_item.status,
      'version', v_item.version,
      'approved_amount', v_item.approved_amount,
      'filing_locked', v_item.filing_locked
    ),
    pg_catalog.jsonb_build_object(
      'status', p_to,
      'version', v_new_version,
      'approved_amount', CASE
        WHEN p_to = 'approved' AND p_approved_amount IS NOT NULL THEN p_approved_amount
        ELSE v_item.approved_amount
      END,
      'filing_locked', v_item.filing_locked,
      '_rpc', pg_catalog.jsonb_build_object(
        'name', 'set_subsidy_status',
        'reason', v_reason,
        'transition_class', v_class,
        'warning_keys', v_warnings
      )
    ),
    v_actor, 'db_rpc', 'user', v_operation_id
  );

  RETURN pg_catalog.jsonb_set(
    pg_catalog.jsonb_set(
      pg_catalog.jsonb_set(v_result, '{dry_run}', 'false'::jsonb, true),
      '{applied}', 'true'::jsonb, true
    ),
    '{result_version}', pg_catalog.to_jsonb(v_new_version), true
  );
END;
$$;

ALTER FUNCTION private.classify_subsidy_status(
  uuid, text, public.subsidy_status, public.subsidy_status, integer,
  boolean, text, integer, integer, integer, text, boolean, boolean
) OWNER TO postgres;
ALTER FUNCTION public.set_subsidy_status(
  uuid, public.subsidy_status, integer, public.subsidy_status, text, integer, boolean
) OWNER TO postgres;

REVOKE ALL ON FUNCTION private.classify_subsidy_status(
  uuid, text, public.subsidy_status, public.subsidy_status, integer,
  boolean, text, integer, integer, integer, text, boolean, boolean
) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.set_subsidy_status(
  uuid, public.subsidy_status, integer, public.subsidy_status, text, integer, boolean
) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.set_subsidy_status(
  uuid, public.subsidy_status, integer, public.subsidy_status, text, integer, boolean
) TO authenticated;

COMMIT;
