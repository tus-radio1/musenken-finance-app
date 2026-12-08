-- Issue #90, PR6c: close the remaining direct item-content writes on linked
-- subsidy items that carry links, and fix the open PR6a review findings.
-- Spec: .claude/docs/plans/subsidy-pr6-spec.md sections 3.4, 7 and 11
-- (stage 6c); reviews .claude/docs/reviews/pr6a-review.md (S1, S2, N1).
--
-- Compatible with the currently deployed application (PR6b):
--   * Data API callers (authenticated, anon) can no longer change the group,
--     applicant, fiscal year or requested amount (申請額) of a linked item that
--     has at least one link of any role. Unchanged values in a full-row update
--     pass. The PR6b app already refuses these edits early with the same
--     error key (subsidy_item_linked_content_locked) and maps it.
--     This also closes PR6a review S2: while an item is in 領収書受領済 its
--     requested amount can no longer be raised, so the partial-purchase
--     acknowledgement given at entry into 領収書受領済 stays valid for C -> S.
--   * PR6a review S1: a linked item whose links still point at a live,
--     non-rejected transaction cannot be soft-deleted (Data API or
--     soft_delete_subsidy_item). Every PR5/PR6 purchase RPC refuses a
--     soft-deleted item, so such a delete would strand its purchases (a
--     refunded one could never be corrected). The purchases are removed or
--     corrected first; then the item can be deleted. The PR6b app shows its
--     generic delete error for the new key until the app follow-up lands.
--   * PR6a review N1: the set_subsidy_status audit records the effective
--     partial-purchase acknowledgement (C -> S: the one given at entry into
--     領収書受領済) and keeps the raw parameter as
--     partial_purchase_confirmed_input. Signature, result and behaviour are
--     unchanged; exactly one overload remains.
-- Trusted writers (service role, migrations, definer RPCs other than
-- soft_delete_subsidy_item) keep their behaviour. Legacy items and linked
-- items without links are untouched. No data is changed and the feature flag
-- is not touched (asserted 'false').
--
-- Locking: the guard and soft_delete_subsidy_item read links and
-- transactions without locking them while holding only the item row lock, so
-- no transaction lock is ever taken after an item lock. A refused group
-- change fails before the deferred PR4 I4 check is queued (spec risk R4).

BEGIN;

DO $assert$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.system_config AS sc
    WHERE sc.key = 'subsidy_linked_ledger_enabled' AND sc.value IS DISTINCT FROM 'false'
  ) THEN
    RAISE EXCEPTION 'PR6c must not run with the linked ledger flag enabled';
  END IF;
END;
$assert$;

-- ---------------------------------------------------------------------------
-- 1. Link facts for the guards (definer: the invoker may not see every
--    linked transaction through RLS)
-- ---------------------------------------------------------------------------

-- A link whose transaction is live and not rejected still needs the item:
-- the purchase can be approved, refunded, edited, deleted or corrected only
-- through RPCs that refuse a soft-deleted item. Rejected and deleted
-- purchases are history.
CREATE FUNCTION private.subsidy_item_has_active_links(p_item_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.subsidy_item_links AS l
    JOIN public.transactions AS t ON t.id = l.transaction_id
    WHERE l.subsidy_item_id = p_item_id
      AND t.deleted_at IS NULL
      AND t.approval_status IS DISTINCT FROM 'rejected'
  );
$$;

ALTER FUNCTION private.subsidy_item_has_active_links(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.subsidy_item_has_active_links(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
-- Called from the SECURITY INVOKER guard below, like subsidy_item_has_links.
GRANT EXECUTE ON FUNCTION private.subsidy_item_has_active_links(uuid)
  TO authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2. Data API guard for linked items with links (spec 3.4) and soft delete
-- ---------------------------------------------------------------------------
-- SECURITY INVOKER: trusted callers keep their own current_user and pass.
-- The name sorts after guard_subsidy_items_filing_freeze and
-- guard_subsidy_items_ledger_mode, so a filed item still reports
-- subsidy_item_filing_locked and the PR4 S3/S4 errors keep their precedence.
CREATE FUNCTION private.guard_subsidy_items_linked_content()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  IF current_user NOT IN ('authenticated', 'anon')
    OR OLD.ledger_mode IS DISTINCT FROM 'linked'
  THEN
    RETURN NEW;
  END IF;

  -- The requested amount is the baseline of the partial-purchase
  -- acknowledgement; group, applicant and year must match the links.
  IF ROW(NEW.accounting_group_id, NEW.applicant_id, NEW.fiscal_year_id, NEW.requested_amount)
      IS DISTINCT FROM
     ROW(OLD.accounting_group_id, OLD.applicant_id, OLD.fiscal_year_id, OLD.requested_amount)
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
$$;

ALTER FUNCTION private.guard_subsidy_items_linked_content() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.guard_subsidy_items_linked_content()
  FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER guard_subsidy_items_linked_content
  BEFORE UPDATE ON public.subsidy_items
  FOR EACH ROW EXECUTE FUNCTION private.guard_subsidy_items_linked_content();

-- ---------------------------------------------------------------------------
-- 3. soft_delete_subsidy_item: refuse linked items with active links (S1)
-- ---------------------------------------------------------------------------
-- The live definition with one added check after the privilege checks. The
-- item row is locked first, so a link written concurrently is either visible
-- to the check or its writer waits and then finds the item deleted. A filed
-- item is left to the filing freeze guard (subsidy_item_filing_locked).
CREATE OR REPLACE FUNCTION public.soft_delete_subsidy_item(p_id uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  deleted_id uuid;
  v_item record;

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
  IF NOT public.is_accounting_or_admin() THEN
    RAISE EXCEPTION 'Insufficient privileges to soft-delete a subsidy item'
      USING ERRCODE = '42501';
  END IF;

  -- PR6c (review S1): purchases linked to a deleted item could never be
  -- decided, edited, deleted or corrected again.
  SELECT si.ledger_mode, si.filing_locked INTO v_item
  FROM public.subsidy_items AS si
  WHERE si.id = p_id AND si.deleted_at IS NULL
  FOR UPDATE;
  IF FOUND AND v_item.ledger_mode = 'linked' AND NOT v_item.filing_locked
    AND private.subsidy_item_has_active_links(p_id)
  THEN
    RAISE EXCEPTION 'subsidy_item_linked_delete_locked' USING ERRCODE = '42501';
  END IF;

  UPDATE public.subsidy_items
  SET deleted_at = now()
  WHERE id = p_id AND deleted_at IS NULL
  RETURNING id INTO deleted_id;
  RETURN deleted_id;
END;
$function$;

-- Owner and ACL as before (CREATE OR REPLACE keeps them; restated).
ALTER FUNCTION public.soft_delete_subsidy_item(uuid) OWNER TO postgres;
REVOKE EXECUTE ON FUNCTION public.soft_delete_subsidy_item(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.soft_delete_subsidy_item(uuid) TO authenticated;

-- ---------------------------------------------------------------------------
-- 4. set_subsidy_status: audit the effective partial acknowledgement (N1)
-- ---------------------------------------------------------------------------
-- The PR6a definition verbatim except the _rpc.partial_purchase_confirmed
-- value (effective acknowledgement) and the added
-- partial_purchase_confirmed_input (raw parameter). CREATE OR REPLACE keeps
-- the single overload, owner and ACL; they are restated below.
CREATE OR REPLACE FUNCTION public.set_subsidy_status(
  p_id uuid,
  p_expected_from public.subsidy_status,
  p_expected_version integer,
  p_to public.subsidy_status,
  p_reason text DEFAULT NULL,
  p_approved_amount integer DEFAULT NULL,
  p_dry_run boolean DEFAULT false,
  p_partial_purchase_confirmed boolean DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_item public.subsidy_items%ROWTYPE;
  v_ledger_mode text;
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
  v_tx_ids_before uuid[];
  v_tx_ids_after uuid[];
  v_evidence jsonb;
  v_grant_link_count bigint;
  v_filing_count bigint;
  v_last_filing_id uuid;
  v_last_filing_no integer;
  v_filing_id uuid;
  v_filing_no integer;
  v_partial_confirmed boolean;
  v_snapshot jsonb;
  v_snapshot_sha256 text;
  v_new_filing_locked boolean;
BEGIN
  BEGIN
    IF p_id IS NULL OR p_expected_from IS NULL OR p_expected_version IS NULL
      OR p_to IS NULL OR p_dry_run IS NULL OR p_expected_version <= 0 THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;

    v_reason := NULLIF(pg_catalog.btrim(COALESCE(p_reason, '')), '');
    IF pg_catalog.char_length(COALESCE(v_reason, '')) > 1000
      OR (p_approved_amount IS NOT NULL AND p_approved_amount < 0)
      OR (p_approved_amount IS NOT NULL AND p_to <> 'approved')
      OR (p_partial_purchase_confirmed IS NOT NULL
          AND p_to NOT IN ('receipt_received', 'receipt_submitted')) THEN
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

    -- Dispatch on an unlocked read; each branch re-checks the mode under its
    -- item lock.
    SELECT item.ledger_mode INTO v_ledger_mode
    FROM public.subsidy_items AS item
    WHERE item.id = p_id AND item.deleted_at IS NULL;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'subsidy_item_not_found' USING ERRCODE = 'P0002';
    END IF;

    IF v_ledger_mode IS DISTINCT FROM 'linked' THEN
      -- -------------------------------------------------------------------
      -- Legacy items: the PR2 body, unchanged.
      -- -------------------------------------------------------------------
      IF p_partial_purchase_confirmed IS NOT NULL THEN
        RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
      END IF;

      SELECT item.* INTO v_item
      FROM public.subsidy_items AS item
      WHERE item.id = p_id AND item.deleted_at IS NULL
      FOR UPDATE;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'subsidy_item_not_found' USING ERRCODE = 'P0002';
      END IF;
      IF v_item.ledger_mode IS DISTINCT FROM v_ledger_mode THEN
        RAISE EXCEPTION 'subsidy_status_conflict' USING ERRCODE = '55000';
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
    END IF;

    -- ---------------------------------------------------------------------
    -- Linked items (spec 4.2): transactions first, then the item.
    -- ---------------------------------------------------------------------
    v_tx_ids_before := ARRAY(
      SELECT DISTINCT l.transaction_id
      FROM public.subsidy_item_links AS l
      WHERE l.subsidy_item_id = p_id
      ORDER BY l.transaction_id
    );
    PERFORM 1
    FROM public.transactions AS t
    WHERE t.id = ANY (v_tx_ids_before)
    ORDER BY t.id
    FOR SHARE;

    SELECT item.* INTO v_item
    FROM public.subsidy_items AS item
    WHERE item.id = p_id AND item.deleted_at IS NULL
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'subsidy_item_not_found' USING ERRCODE = 'P0002';
    END IF;
    IF v_item.ledger_mode IS DISTINCT FROM 'linked' THEN
      RAISE EXCEPTION 'subsidy_status_conflict' USING ERRCODE = '55000';
    END IF;

    -- A link added or removed before the item lock was granted would leave
    -- a transaction unlocked: refuse instead of evaluating stale evidence.
    v_tx_ids_after := ARRAY(
      SELECT DISTINCT l.transaction_id
      FROM public.subsidy_item_links AS l
      WHERE l.subsidy_item_id = p_id
      ORDER BY l.transaction_id
    );
    IF v_tx_ids_after IS DISTINCT FROM v_tx_ids_before THEN
      RAISE EXCEPTION 'subsidy_status_conflict' USING ERRCODE = '55000';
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

    v_evidence := private.subsidy_linked_receipt_evidence(p_id);
    SELECT count(*) INTO v_grant_link_count
    FROM public.subsidy_item_links AS gl
    JOIN public.transactions AS gt ON gt.id = gl.transaction_id
    WHERE gl.subsidy_item_id = p_id
      AND gl.role = 'grant'
      AND gt.deleted_at IS NULL
      AND gt.approval_status <> 'rejected';
    SELECT count(*) INTO v_filing_count
    FROM public.subsidy_item_filings AS f
    WHERE f.subsidy_item_id = p_id;
    SELECT f.id, f.filing_no INTO v_last_filing_id, v_last_filing_no
    FROM public.subsidy_item_filings AS f
    WHERE f.subsidy_item_id = p_id
    ORDER BY f.filing_no DESC
    LIMIT 1;

    v_result := private.classify_linked_subsidy_status(
      v_item.id,
      v_item.status,
      p_to,
      v_item.version,
      v_item.filing_locked,
      v_item.approved_amount,
      p_approved_amount,
      v_reason,
      NOT v_is_current_year,
      v_is_admin,
      p_partial_purchase_confirmed,
      v_evidence,
      v_grant_link_count,
      v_filing_count,
      COALESCE(v_last_filing_no, 0) + 1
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
        WHEN 'subsidy_purchase_confirmation_incomplete' THEN
          RAISE EXCEPTION 'subsidy_purchase_confirmation_incomplete' USING ERRCODE = '22023';
        WHEN 'subsidy_purchase_partial_confirmation_required' THEN
          RAISE EXCEPTION 'subsidy_purchase_partial_confirmation_required' USING ERRCODE = '22023';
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

    -- One item UPDATE, one version bump. filing_locked is only ever set.
    v_new_filing_locked := v_item.filing_locked OR p_to = 'receipt_submitted';
    UPDATE public.subsidy_items AS item
    SET status = p_to,
        approved_amount = CASE
          WHEN p_to = 'approved' AND p_approved_amount IS NOT NULL THEN p_approved_amount
          ELSE item.approved_amount
        END,
        filing_locked = v_new_filing_locked,
        updated_at = pg_catalog.now()
    WHERE item.id = p_id
    RETURNING item.version INTO v_new_version;

    v_operation_id := pg_catalog.gen_random_uuid();

    IF p_to = 'receipt_submitted' THEN
      -- The item lock serializes filing numbers.
      v_filing_no := COALESCE(v_last_filing_no, 0) + 1;
      -- For C -> S the acknowledgement was given at entry into C.
      v_partial_confirmed := CASE
        WHEN v_item.status = 'receipt_received' THEN (v_evidence ->> 'partial_purchase')::boolean
        ELSE COALESCE(p_partial_purchase_confirmed, false)
      END;
      v_snapshot := private.subsidy_linked_filing_snapshot(
        v_item,
        (v_evidence ->> 'confirmed_total')::bigint,
        (v_evidence ->> 'partial_purchase')::boolean,
        v_partial_confirmed,
        v_last_filing_id
      );
      v_snapshot_sha256 := pg_catalog.encode(
        pg_catalog.sha256(pg_catalog.convert_to(v_snapshot::text, 'UTF8')), 'hex');

      INSERT INTO public.subsidy_item_filings (
        subsidy_item_id, filing_no, item_version, from_status, filed_by, reason,
        snapshot, snapshot_sha256, receipt_paths, operation_id
      ) VALUES (
        p_id, v_filing_no, v_new_version, v_item.status, v_actor, v_reason,
        v_snapshot, v_snapshot_sha256,
        ARRAY(
          SELECT DISTINCT public.receipt_reference_name(purchase.value ->> 'receipt_url')
          FROM pg_catalog.jsonb_array_elements(v_snapshot -> 'purchases') AS purchase(value)
          WHERE NULLIF(pg_catalog.btrim(COALESCE(purchase.value ->> 'receipt_url', '')), '') IS NOT NULL
          ORDER BY 1
        ),
        v_operation_id
      )
      RETURNING id INTO v_filing_id;
    END IF;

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
        'filing_locked', v_new_filing_locked,
        '_rpc', pg_catalog.jsonb_build_object(
          'name', 'set_subsidy_status',
          'reason', v_reason,
          'transition_class', v_class,
          'warning_keys', v_warnings,
          'ledger_mode', 'linked',
          'evidence', v_result -> 'linked',
          'partial_purchase_confirmed', CASE
            WHEN p_to = 'receipt_submitted' THEN v_partial_confirmed
            ELSE p_partial_purchase_confirmed
          END,
          'partial_purchase_confirmed_input', p_partial_purchase_confirmed,
          'filing_id', v_filing_id,
          'filing_no', v_filing_no,
          'snapshot_sha256', v_snapshot_sha256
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
  EXCEPTION
    WHEN deadlock_detected OR serialization_failure THEN
      RAISE EXCEPTION 'subsidy_status_conflict' USING ERRCODE = '55000';
  END;
END;
$$;

ALTER FUNCTION public.set_subsidy_status(
  uuid, public.subsidy_status, integer, public.subsidy_status, text, integer, boolean, boolean
) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.set_subsidy_status(
  uuid, public.subsidy_status, integer, public.subsidy_status, text, integer, boolean, boolean
) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.set_subsidy_status(
  uuid, public.subsidy_status, integer, public.subsidy_status, text, integer, boolean, boolean
) TO authenticated;

-- ---------------------------------------------------------------------------
-- Preconditions that the new rules hold for existing rows, and end state
-- ---------------------------------------------------------------------------
DO $verify$
BEGIN
  -- S1 invariant from now on: no soft-deleted linked item has active links.
  IF EXISTS (
    SELECT 1 FROM public.subsidy_items AS si
    WHERE si.deleted_at IS NOT NULL
      AND si.ledger_mode = 'linked'
      AND private.subsidy_item_has_active_links(si.id)
  ) THEN
    RAISE EXCEPTION 'PR6c expects no soft-deleted linked item with live, non-rejected links';
  END IF;
  IF (SELECT count(*) FROM pg_catalog.pg_proc AS p
      JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'set_subsidy_status') <> 1 THEN
    RAISE EXCEPTION 'exactly one set_subsidy_status overload must exist';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_trigger AS tg
    WHERE tg.tgrelid = 'public.subsidy_items'::regclass
      AND tg.tgname = 'guard_subsidy_items_linked_content'
      AND NOT tg.tgisinternal
  ) THEN
    RAISE EXCEPTION 'guard_subsidy_items_linked_content is missing';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.system_config AS sc
    WHERE sc.key = 'subsidy_linked_ledger_enabled' AND sc.value IS DISTINCT FROM 'false'
  ) THEN
    RAISE EXCEPTION 'PR6c must not run with the linked ledger flag enabled';
  END IF;
END;
$verify$;

COMMIT;
