-- Issue #90 PR5c: close direct writes to linked subsidy purchases.
-- Spec: .claude/docs/plans/subsidy-pr5-spec.md section 8.
--
-- Deploy only after the PR5b application, whose linked purchase operations
-- go through the PR5a RPCs. Once this runs:
--   * Data API callers (authenticated, anon) can no longer change any column
--     of a transaction that carries purchase links: approval fields, wallet,
--     description, remarks, receipt and the rest. Updates that change nothing
--     substantive still succeed. The purchase RPCs run as their owner and are
--     unaffected; so are trusted maintenance callers, which stay bound by
--     PR4's locked-row protection and its reimbursement exception (T6/T7).
--   * update_own_subsidy_item refuses every receipt patch on a linked item.
-- Unlinked transactions, grant rows (PR4 T5) and legacy items keep their
-- behaviour. No data is changed and the feature flag is not touched.

BEGIN;

-- ---------------------------------------------------------------------------
-- 1. Direct-write guard for linked purchase transactions
-- ---------------------------------------------------------------------------
-- SECURITY INVOKER, like PR4's guard: the RPCs and trusted callers keep their
-- own current_user. The trigger name sorts after guard_transactions_write and
-- reject_claimed_transaction_receipt, so the existing, more specific errors
-- (PR4 T1-T7, #84 protected columns, claimed receipts) are raised first and
-- this guard only closes what they leave open.
CREATE FUNCTION private.guard_subsidy_purchase_direct_writes()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_state record;
BEGIN
  IF current_user NOT IN ('authenticated', 'anon') THEN
    RETURN NEW;
  END IF;
  -- No-op updates (nothing but updated_at) stay allowed. version is managed
  -- by zz_transactions_version, which runs later and rejects caller writes.
  IF (pg_catalog.to_jsonb(NEW) - 'updated_at' - 'version')
     = (pg_catalog.to_jsonb(OLD) - 'updated_at' - 'version')
  THEN
    RETURN NEW;
  END IF;

  SELECT * INTO v_state FROM private.transaction_subsidy_link_state(OLD.id);
  -- Grant rows are governed by PR4 T5 (and PR7); unlinked rows are untouched.
  IF v_state.has_links IS DISTINCT FROM true OR v_state.has_grant THEN
    RETURN NEW;
  END IF;

  RAISE EXCEPTION 'subsidy_purchase_rpc_required' USING ERRCODE = '42501';
END;
$$;

ALTER FUNCTION private.guard_subsidy_purchase_direct_writes() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.guard_subsidy_purchase_direct_writes()
  FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER subsidy_purchase_direct_write_guard
  BEFORE UPDATE ON public.transactions
  FOR EACH ROW EXECUTE FUNCTION private.guard_subsidy_purchase_direct_writes();

-- ---------------------------------------------------------------------------
-- 2. update_own_subsidy_item: no item-level receipt for linked items
-- ---------------------------------------------------------------------------
-- The live definition (including the Tier 7 gate added by
-- 20261204180000_enforce_read_visibility) is reproduced verbatim apart from
-- the PR5c check. CREATE OR REPLACE keeps the owner and ACL; they are
-- restated so the end state does not depend on history.
CREATE OR REPLACE FUNCTION public.update_own_subsidy_item(p_id uuid, p_expected_status subsidy_status, p_patch jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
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
  IF auth.uid() IS NOT NULL AND public.is_tier7() THEN
    RAISE EXCEPTION 'Tier 7 users cannot perform financial or administrative mutations' USING ERRCODE = '42501';
  END IF;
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
  -- PR5c: a linked item's receipt lives on its purchase transaction. Any
  -- receipt patch is refused, including one that repeats the current value;
  -- remarks stay editable, and legacy items keep their receipt behaviour.
  IF v_item.ledger_mode = 'linked' AND p_patch ? 'receipt_url' THEN
    RAISE EXCEPTION 'subsidy_linked_receipt_on_transaction' USING ERRCODE = '42501';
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

ALTER FUNCTION public.update_own_subsidy_item(uuid, public.subsidy_status, jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.update_own_subsidy_item(uuid, public.subsidy_status, jsonb)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.update_own_subsidy_item(uuid, public.subsidy_status, jsonb) TO authenticated;

-- The feature flag stays off in every PR5 stage.
DO $assert$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.system_config
    WHERE key = 'subsidy_linked_ledger_enabled' AND value IS DISTINCT FROM 'false'
  ) THEN
    RAISE EXCEPTION 'PR5c must not run with subsidy_linked_ledger_enabled enabled';
  END IF;
END;
$assert$;

COMMIT;
