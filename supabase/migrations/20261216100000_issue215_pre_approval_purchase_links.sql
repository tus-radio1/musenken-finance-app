-- Issue #215 PR B1 (database): link purchases to subsidy items before
-- 審査通過, and let an applicant link their own pending expense.
-- Design: .claude/docs/plans/issue-215-pr-b-applicant-link.md (with the
-- 2026-12-13 addendum). Reverses PR5 Q2 = A on purpose.
--
-- What changes:
--   1. private.subsidy_purchase_assert_items_allocatable accepts items in
--      受付中 / 受付済 / 申請中 as well as 審査通過 (linked mode, same group).
--      Terminal statuses, 領収書受領済 and later stay refused by the other
--      helpers and by this one; legacy_virtual items are never allocatable
--      (double count), exactly as before.
--   2. public.link_existing_subsidy_purchase gains an applicant branch: the
--      creator of a pending expense may attach it to their own items, once
--      (first attachment only). 会計/admin behaviour is unchanged. The audit
--      row records actor_scope.
--   3. public.update_own_subsidy_item refuses a change of accounting group on
--      a linked item that has links (the SECURITY DEFINER path skipped the
--      PR6c guard and only failed at commit with a deferred 23514).
--   4. private.guard_subsidy_items_linked_content leaves the requested amount
--      editable while the item is 受付中 / 受付済 / 申請中; group, applicant
--      and fiscal year stay locked at every status.
--   5. private.classify_linked_subsidy_status: an item may be sent back from
--      受付済 / 申請中 to 受付中 (warn, reason required) when it has purchase
--      links and no grant history. Replaced IN PLACE from the live definition
--      (the PR7 rewrite of PR6a), failing closed when the anchor is missing.
--
-- No table, column, index, policy, enum or function signature changes. The
-- linked-ledger feature flag is deliberately NOT asserted: production runs
-- with it enabled.

BEGIN;

-- ---------------------------------------------------------------------------
-- 1. Items that may receive purchases
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION private.subsidy_purchase_assert_items_allocatable(p_ids uuid[], p_group_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 STABLE
 SET search_path = ''
AS $fn$
BEGIN
  -- Issue #215: purchases may be linked before 審査通過 (reverses PR5 Q2 = A).
  -- 領収書受領済 and later are refused by subsidy_purchase_assert_items_mutable;
  -- 却下 / 申請拒否 / 未執行 need a reopen first; legacy_virtual never.
  IF EXISTS (
    SELECT 1 FROM public.subsidy_items AS si
    WHERE si.id = ANY (p_ids)
      AND (
        si.ledger_mode IS DISTINCT FROM 'linked'
        OR si.status IS NULL
        OR si.status <> ALL (ARRAY[
          'pending', 'accounting_received', 'application_in_progress', 'approved'
        ]::public.subsidy_status[])
      )
  ) THEN
    RAISE EXCEPTION 'subsidy_purchase_state_invalid' USING ERRCODE = '22023';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.subsidy_items AS si
    WHERE si.id = ANY (p_ids) AND si.accounting_group_id IS DISTINCT FROM p_group_id
  ) THEN
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END IF;
END;
$fn$;

ALTER FUNCTION private.subsidy_purchase_assert_items_allocatable(uuid[], uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.subsidy_purchase_assert_items_allocatable(uuid[], uuid)
  FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2. link_existing_subsidy_purchase: applicant branch
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.link_existing_subsidy_purchase(p_transaction_id uuid, p_expected_tx_version integer, p_allocations jsonb, p_expected_items jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = ''
AS $fn$
DECLARE
  v_actor uuid;
  v_is_admin boolean;
  v_is_accounting boolean;
  v_allocations jsonb;
  v_expected jsonb;
  v_tx public.transactions%ROWTYPE;
  v_current jsonb;
  v_union uuid[];
  v_changed uuid[];
  v_version integer;
  v_items jsonb;
  v_items_before jsonb;
  v_privileged boolean;
BEGIN
  BEGIN
    SELECT actor.actor_id, actor.is_admin, actor.is_accounting
    INTO v_actor, v_is_admin, v_is_accounting
    FROM private.subsidy_purchase_actor() AS actor;
    -- Issue #215: members may attach their own pending expense to their own
    -- items; the owner gates below apply only to non-privileged actors.
    v_privileged := v_is_admin OR v_is_accounting;
    IF NOT private.subsidy_linked_ledger_enabled() THEN
      RAISE EXCEPTION 'subsidy_linked_feature_disabled' USING ERRCODE = '42501';
    END IF;
    IF p_transaction_id IS NULL OR p_expected_tx_version IS NULL OR p_expected_tx_version <= 0 THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
    v_allocations := private.subsidy_purchase_parse_allocations(p_allocations);
    v_expected := private.subsidy_purchase_parse_expected(p_expected_items);

    SELECT t.* INTO v_tx
    FROM public.transactions AS t
    WHERE t.id = p_transaction_id
    FOR UPDATE;
    IF NOT FOUND OR NOT private.subsidy_purchase_tx_visible(
      v_tx.created_by, v_tx.accounting_group_id, v_tx.deleted_at, v_actor, v_is_admin
    ) THEN
      RAISE EXCEPTION 'subsidy_purchase_not_found' USING ERRCODE = 'P0002';
    END IF;
    IF NOT public.can_file_into_group(v_tx.accounting_group_id) THEN
      RAISE EXCEPTION 'subsidy_group_filing_denied' USING ERRCODE = '42501';
    END IF;
    IF v_tx.fiscal_year_id IS NULL
      OR NOT EXISTS (SELECT 1 FROM public.fiscal_years AS fy WHERE fy.year = v_tx.fiscal_year_id)
    THEN
      RAISE EXCEPTION 'subsidy_purchase_fiscal_year_invalid' USING ERRCODE = '22023';
    END IF;
    IF NOT v_is_admin AND NOT private.subsidy_purchase_year_is_current(v_tx.fiscal_year_id) THEN
      RAISE EXCEPTION 'subsidy_past_year_denied' USING ERRCODE = '42501';
    END IF;
    IF v_tx.version IS DISTINCT FROM p_expected_tx_version THEN
      RAISE EXCEPTION 'subsidy_purchase_conflict' USING ERRCODE = '55000';
    END IF;
    -- Issue #215 owner gate. It follows the version check on purpose: an
    -- applicant who read the expense before 会計 decided it gets a conflict
    -- and reloads; with a fresh version the gate answers permission_denied.
    IF NOT v_privileged
      AND (v_tx.created_by IS DISTINCT FROM v_actor OR v_tx.approval_status <> 'pending')
    THEN
      RAISE EXCEPTION 'subsidy_purchase_permission_denied' USING ERRCODE = '42501';
    END IF;

    IF v_tx.transaction_kind IS DISTINCT FROM 'expense' OR v_tx.amount >= 0
      OR v_tx.transfer_id IS NOT NULL OR v_tx.subsidy_item_id IS NOT NULL
      OR EXISTS (
        SELECT 1 FROM public.subsidy_item_links AS l
        WHERE l.transaction_id = v_tx.id AND l.role = 'grant'
      )
      OR NOT (
        v_tx.approval_status = 'pending'
        OR private.subsidy_purchase_is_confirmed(v_tx.approval_status, v_tx.approved_by, v_tx.approved_at)
      )
    THEN
      RAISE EXCEPTION 'subsidy_purchase_state_invalid' USING ERRCODE = '22023';
    END IF;
    IF NULLIF(pg_catalog.btrim(COALESCE(v_tx.receipt_url, '')), '') IS NULL THEN
      RAISE EXCEPTION 'subsidy_receipt_required' USING ERRCODE = '22023';
    END IF;

    v_current := private.subsidy_purchase_current_allocations(v_tx.id);
    -- An applicant makes the first attachment only; changing an existing
    -- breakdown goes through update_linked_purchase.
    IF NOT v_privileged AND v_current <> '[]'::jsonb THEN
      RAISE EXCEPTION 'subsidy_purchase_state_invalid' USING ERRCODE = '22023';
    END IF;
    v_union := ARRAY(
      SELECT DISTINCT ids.id
      FROM pg_catalog.unnest(
        private.subsidy_purchase_allocation_ids(v_current)
        || private.subsidy_purchase_allocation_ids(v_allocations)
      ) AS ids(id)
      ORDER BY ids.id
    );
    PERFORM private.subsidy_purchase_lock_items(v_union, v_actor, v_is_admin);
    -- Checked under the item locks, like record_subsidy_purchase.
    IF NOT v_privileged AND EXISTS (
      SELECT 1 FROM public.subsidy_items AS si
      WHERE si.id = ANY (v_union) AND si.applicant_id IS DISTINCT FROM v_actor
    ) THEN
      RAISE EXCEPTION 'subsidy_purchase_permission_denied' USING ERRCODE = '42501';
    END IF;
    IF private.subsidy_purchase_current_allocations(v_tx.id) IS DISTINCT FROM v_current THEN
      RAISE EXCEPTION 'subsidy_purchase_conflict' USING ERRCODE = '55000';
    END IF;
    PERFORM private.subsidy_purchase_check_expected(v_expected, v_union);

    v_changed := private.subsidy_purchase_changed_item_ids(v_current, v_allocations);
    IF pg_catalog.cardinality(v_changed) = 0 THEN
      RETURN private.subsidy_purchase_result(
        'link_existing_subsidy_purchase', v_tx.id, v_tx.version, v_tx.approval_status,
        private.subsidy_purchase_item_states(v_union), true, v_tx.receipt_url, v_tx.receipt_url
      );
    END IF;

    -- Q1=A: a refunded purchase that is already linked is never changed in
    -- place; only its first attachment is allowed.
    IF v_tx.approval_status = 'refunded' AND v_current <> '[]'::jsonb THEN
      RAISE EXCEPTION 'subsidy_transition_consult_required' USING ERRCODE = '42501';
    END IF;
    PERFORM private.subsidy_purchase_assert_items_mutable(v_union);
    PERFORM private.subsidy_purchase_assert_items_allocatable(v_changed, v_tx.accounting_group_id);
    PERFORM private.subsidy_purchase_assert_items_year(v_changed, v_is_admin);
    IF private.subsidy_purchase_allocation_total(v_allocations) > pg_catalog.abs(v_tx.amount::bigint) THEN
      RAISE EXCEPTION 'subsidy_purchase_allocation_exceeded' USING ERRCODE = '22023';
    END IF;

    v_items_before := private.subsidy_purchase_item_states(v_union);
    PERFORM private.subsidy_purchase_apply_allocations(v_tx.id, v_current, v_allocations, v_actor);

    -- Content, wallet, creator and approval are preserved; only the purchase
    -- revision moves, giving exactly one version bump.
    UPDATE public.transactions AS t
    SET subsidy_purchase_revision = t.subsidy_purchase_revision + 1,
        updated_at = pg_catalog.now()
    WHERE t.id = v_tx.id
    RETURNING t.version INTO v_version;

    PERFORM private.subsidy_purchase_bump_items(v_changed);
    v_items := private.subsidy_purchase_item_states(v_union);

    PERFORM private.subsidy_purchase_audit(
      'link_existing_subsidy_purchase', v_tx.id, 'UPDATE', v_actor,
      pg_catalog.jsonb_build_object(
        'transaction_version', v_tx.version,
        'approval_status', v_tx.approval_status,
        'allocations', v_current
      ),
      pg_catalog.jsonb_build_object(
        'transaction_version', v_version,
        'approval_status', v_tx.approval_status,
        'allocations', v_allocations
      ),
      pg_catalog.jsonb_build_object(
        'reason', NULL,
        'approval_preserved', v_tx.approval_status <> 'pending',
        'actor_scope', CASE WHEN v_privileged THEN 'manager' ELSE 'owner' END,
        'affected_item_ids', pg_catalog.to_jsonb(v_changed),
        'items_before', v_items_before,
        'items_after', v_items
      )
    );

    RETURN private.subsidy_purchase_result(
      'link_existing_subsidy_purchase', v_tx.id, v_version, v_tx.approval_status,
      v_items, false, v_tx.receipt_url, v_tx.receipt_url
    );
  EXCEPTION
    WHEN deadlock_detected OR serialization_failure THEN
      RAISE EXCEPTION 'subsidy_purchase_conflict' USING ERRCODE = '55000';
    WHEN invalid_text_representation OR numeric_value_out_of_range
      OR invalid_datetime_format OR datetime_field_overflow
      OR string_data_right_truncation THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END;
END;
$fn$;

ALTER FUNCTION public.link_existing_subsidy_purchase(uuid, integer, jsonb, jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.link_existing_subsidy_purchase(uuid, integer, jsonb, jsonb)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.link_existing_subsidy_purchase(uuid, integer, jsonb, jsonb)
  TO authenticated;

-- ---------------------------------------------------------------------------
-- 3. update_own_subsidy_item: early refusal of a group change on a linked item
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.update_own_subsidy_item(p_id uuid, p_expected_status subsidy_status, p_patch jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = ''
AS $fn$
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

  -- Issue #215: this SECURITY DEFINER path skips the PR6c content guard. A
  -- purchase link requires the item and the purchase to share an accounting
  -- group, so refuse the move here instead of failing at commit (23514).
  -- The requested amount stays editable while the item is 受付中.
  IF v_item.ledger_mode = 'linked'
    AND p_patch ? 'accounting_group_id'
    AND (p_patch ->> 'accounting_group_id')::uuid IS DISTINCT FROM v_item.accounting_group_id
    AND private.subsidy_item_has_links(v_item.id)
  THEN
    RAISE EXCEPTION 'subsidy_item_linked_content_locked' USING ERRCODE = '42501';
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
$fn$;

ALTER FUNCTION public.update_own_subsidy_item(uuid, public.subsidy_status, jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.update_own_subsidy_item(uuid, public.subsidy_status, jsonb)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.update_own_subsidy_item(uuid, public.subsidy_status, jsonb)
  TO authenticated;

-- ---------------------------------------------------------------------------
-- 4. Content guard: requested amount free before 審査通過
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION private.guard_subsidy_items_linked_content()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path = ''
AS $fn$
BEGIN
  IF current_user NOT IN ('authenticated', 'anon')
    OR OLD.ledger_mode IS DISTINCT FROM 'linked'
  THEN
    RETURN NEW;
  END IF;

  -- Group, applicant and year must match the links at every status. The
  -- requested amount is the baseline of the partial-purchase acknowledgement,
  -- which only exists from 領収書受領済 on, so it stays editable while the
  -- item is 受付中 / 受付済 / 申請中 (issue #215) and is locked from 審査通過.
  IF (
      ROW(NEW.accounting_group_id, NEW.applicant_id, NEW.fiscal_year_id)
        IS DISTINCT FROM
      ROW(OLD.accounting_group_id, OLD.applicant_id, OLD.fiscal_year_id)
      OR (
        NEW.requested_amount IS DISTINCT FROM OLD.requested_amount
        AND OLD.status NOT IN (
          'pending'::public.subsidy_status,
          'accounting_received'::public.subsidy_status,
          'application_in_progress'::public.subsidy_status
        )
      )
    )
    AND private.subsidy_item_has_links(OLD.id)
  THEN
    RAISE EXCEPTION 'subsidy_item_linked_content_locked' USING ERRCODE = '42501';
  END IF;

  IF OLD.deleted_at IS NULL AND NEW.deleted_at IS NOT NULL
    AND private.subsidy_item_has_active_links(OLD.id)
  THEN
    RAISE EXCEPTION 'subsidy_item_linked_delete_locked' USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$fn$;

ALTER FUNCTION private.guard_subsidy_items_linked_content() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.guard_subsidy_items_linked_content()
  FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 5. Classifier: 受付済 / 申請中 -> 受付中 allowed with purchase links
-- ---------------------------------------------------------------------------
-- Rewritten in place from the live definition, never restated from the PR6a
-- source: the live body carries PR7's grant rules. Fails closed when the
-- anchor line is not found exactly once.
DO $classifier$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  v_definition := pg_catalog.replace(pg_catalog.pg_get_functiondef(
    'private.classify_linked_subsidy_status(uuid,public.subsidy_status,public.subsidy_status,integer,boolean,integer,integer,text,boolean,boolean,boolean,jsonb,bigint,bigint,integer)'::regprocedure), E'\r', '');

  v_old := $old$  ELSIF p_to = 'pending' AND v_purchase_link_count + v_historical_grant_count > 0 THEN$old$;
  v_new := $new$  ELSIF p_to = 'pending' AND (
    v_historical_grant_count > 0
    OR (
      v_purchase_link_count > 0
      AND p_from NOT IN (
        'accounting_received'::public.subsidy_status,
        'application_in_progress'::public.subsidy_status
      )
    )
  ) THEN$new$;
  IF (pg_catalog.length(v_definition)
      - pg_catalog.length(pg_catalog.replace(v_definition, v_old, '')))
     <> pg_catalog.length(v_old) THEN
    RAISE EXCEPTION 'issue215 expected exactly one O6 anchor in the live linked classifier';
  END IF;
  v_definition := pg_catalog.replace(v_definition, v_old, v_new);
  IF pg_catalog.strpos(v_definition, v_new) = 0 OR pg_catalog.strpos(v_definition, v_old) > 0 THEN
    RAISE EXCEPTION 'issue215 O6 rewrite did not apply';
  END IF;
  EXECUTE v_definition;
END;
$classifier$;

ALTER FUNCTION private.classify_linked_subsidy_status(
  uuid, public.subsidy_status, public.subsidy_status, integer, boolean, integer,
  integer, text, boolean, boolean, boolean, jsonb, bigint, bigint, integer
) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.classify_linked_subsidy_status(
  uuid, public.subsidy_status, public.subsidy_status, integer, boolean, integer,
  integer, text, boolean, boolean, boolean, jsonb, bigint, bigint, integer
) FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 6. Post-conditions (the linked-ledger flag is intentionally not asserted)
-- ---------------------------------------------------------------------------
DO $assert$
DECLARE
  v_fn text;
BEGIN
  FOREACH v_fn IN ARRAY ARRAY[
    'link_existing_subsidy_purchase', 'update_own_subsidy_item'
  ]
  LOOP
    IF (SELECT pg_catalog.count(*) FROM pg_catalog.pg_proc AS p
        JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public' AND p.proname = v_fn) <> 1 THEN
      RAISE EXCEPTION 'exactly one % overload must exist', v_fn;
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM pg_catalog.pg_proc AS p
      JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = v_fn
        AND p.prosecdef
        AND p.proowner = 'postgres'::regrole
        AND p.proconfig @> ARRAY['search_path=""']
        AND NOT pg_catalog.has_function_privilege('anon', p.oid, 'EXECUTE')
        AND pg_catalog.has_function_privilege('authenticated', p.oid, 'EXECUTE')
    ) THEN
      RAISE EXCEPTION '% must be SECURITY DEFINER, search_path-pinned, owned by postgres and callable by authenticated only', v_fn;
    END IF;
  END LOOP;

  FOREACH v_fn IN ARRAY ARRAY[
    'subsidy_purchase_assert_items_allocatable',
    'guard_subsidy_items_linked_content',
    'classify_linked_subsidy_status'
  ]
  LOOP
    IF (SELECT pg_catalog.count(*) FROM pg_catalog.pg_proc AS p
        JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
        WHERE n.nspname = 'private' AND p.proname = v_fn) <> 1 THEN
      RAISE EXCEPTION 'exactly one private.% overload must exist', v_fn;
    END IF;
    IF EXISTS (
      SELECT 1 FROM pg_catalog.pg_proc AS p
      JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
      WHERE n.nspname = 'private' AND p.proname = v_fn
        AND (
          p.proowner IS DISTINCT FROM 'postgres'::regrole
          OR p.proconfig IS NULL
          OR NOT (p.proconfig @> ARRAY['search_path=""'])
          OR pg_catalog.has_function_privilege('anon', p.oid, 'EXECUTE')
          OR pg_catalog.has_function_privilege('authenticated', p.oid, 'EXECUTE')
        )
    ) THEN
      RAISE EXCEPTION 'private.% must be owned by postgres, search_path-pinned and not callable by API roles', v_fn;
    END IF;
  END LOOP;

  -- The helper accepts the four working statuses and nothing else.
  IF pg_catalog.pg_get_functiondef(
       'private.subsidy_purchase_assert_items_allocatable(uuid[],uuid)'::regprocedure
     ) NOT LIKE '%''pending'', ''accounting_received'', ''application_in_progress'', ''approved''%' THEN
    RAISE EXCEPTION 'allocatable helper does not accept pre-approval statuses';
  END IF;

  -- The classifier keeps PR7's grant rules and carries the new O6 rule.
  IF pg_catalog.pg_get_functiondef(
       'private.classify_linked_subsidy_status(uuid,public.subsidy_status,public.subsidy_status,integer,boolean,integer,integer,text,boolean,boolean,boolean,jsonb,bigint,bigint,integer)'::regprocedure
     ) NOT LIKE '%v_historical_grant_count > 0%AND p_from NOT IN%'
     OR pg_catalog.pg_get_functiondef(
       'private.classify_linked_subsidy_status(uuid,public.subsidy_status,public.subsidy_status,integer,boolean,integer,integer,text,boolean,boolean,boolean,jsonb,bigint,bigint,integer)'::regprocedure
     ) NOT LIKE '%v_grant_stats%' THEN
    RAISE EXCEPTION 'classifier lost PR7 grant rules or the O6 rewrite is missing';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_trigger AS tg
    WHERE tg.tgrelid = 'public.subsidy_items'::regclass
      AND tg.tgname = 'guard_subsidy_items_linked_content'
      AND NOT tg.tgisinternal
  ) THEN
    RAISE EXCEPTION 'guard_subsidy_items_linked_content trigger is missing';
  END IF;
END;
$assert$;

COMMIT;
