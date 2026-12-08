-- Issue #90, PR6a: linked subsidy lifecycle, filing lock and snapshot,
-- refunded-purchase correction and snapshot receipt retention.
-- Spec: .claude/docs/plans/subsidy-pr6-spec.md sections 3-7 and 11 (stage 6a).
--
-- Compatible with the currently deployed application (PR5b):
--   * set_subsidy_status keeps its seven named parameters; the one new
--     trailing parameter is defaulted, and exactly one overload remains.
--   * Legacy items run the PR2 body and classifier unchanged.
--   * The filing table is new and empty; the freeze guard only binds rows
--     with filing_locked = true, of which none exist at deploy (asserted).
--   * correct_linked_purchase_allocation is a new object.
--   * claim_receipt_cleanup keeps its signature, owner and ACL.
--   * The linked-ledger feature flag is not touched (asserted 'false').
--
-- Locking contract (unchanged from PR4/PR5): transactions first, in id order,
-- then subsidy items in id order. No function below locks a transaction after
-- it holds an item lock. Conflicts raise 55000, never a class-40 SQLSTATE.

BEGIN;

DO $assert$
BEGIN
  IF EXISTS (SELECT 1 FROM public.subsidy_items AS si WHERE si.filing_locked) THEN
    RAISE EXCEPTION 'PR6a expects no filing-locked subsidy item before the freeze guard exists';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.system_config AS sc
    WHERE sc.key = 'subsidy_linked_ledger_enabled' AND sc.value IS DISTINCT FROM 'false'
  ) THEN
    RAISE EXCEPTION 'PR6a must not run with the linked ledger flag enabled';
  END IF;
END;
$assert$;

-- ---------------------------------------------------------------------------
-- 3.1 Filing records (append-only; raw snapshots are manager-only)
-- ---------------------------------------------------------------------------

CREATE TABLE public.subsidy_item_filings (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  subsidy_item_id  uuid NOT NULL REFERENCES public.subsidy_items(id) ON DELETE RESTRICT,
  filing_no        integer NOT NULL
    CONSTRAINT subsidy_item_filings_filing_no_check CHECK (filing_no > 0),
  item_version     integer NOT NULL
    CONSTRAINT subsidy_item_filings_item_version_check CHECK (item_version > 0),
  from_status      public.subsidy_status NOT NULL,
  filed_by         uuid NOT NULL REFERENCES public.profiles(id),
  filed_at         timestamptz NOT NULL DEFAULT now(),
  reason           text
    CONSTRAINT subsidy_item_filings_reason_check CHECK (reason IS NULL OR char_length(reason) <= 1000),
  snapshot         jsonb NOT NULL
    CONSTRAINT subsidy_item_filings_snapshot_check CHECK (
      jsonb_typeof(snapshot) = 'object' AND snapshot ->> 'schema_version' = '1'
    ),
  snapshot_sha256  text NOT NULL
    CONSTRAINT subsidy_item_filings_snapshot_sha256_check CHECK (snapshot_sha256 ~ '^[0-9a-f]{64}$'),
  receipt_paths    text[] NOT NULL DEFAULT '{}',
  operation_id     uuid NOT NULL
    CONSTRAINT subsidy_item_filings_operation_id_key UNIQUE,
  CONSTRAINT subsidy_item_filings_item_no_key UNIQUE (subsidy_item_id, filing_no)
);
ALTER TABLE public.subsidy_item_filings OWNER TO postgres;
COMMENT ON TABLE public.subsidy_item_filings IS
  'Immutable record of each submission of a linked subsidy item to the student-support office (entry into receipt_submitted). Written only by set_subsidy_status; paired with its db_rpc audit row by operation_id.';
COMMENT ON COLUMN public.subsidy_item_filings.receipt_paths IS
  'Storage object names (receipt_reference_name form) of every purchase in the snapshot. Receipt cleanup treats them as references.';

REVOKE ALL ON TABLE public.subsidy_item_filings FROM PUBLIC, anon, authenticated, service_role;
-- service_role: the server-side receipt cleanup pages this table; without
-- the grant its reference check fails closed and nothing is ever removed.
GRANT SELECT ON TABLE public.subsidy_item_filings TO authenticated, service_role;
ALTER TABLE public.subsidy_item_filings ENABLE ROW LEVEL SECURITY;

-- Snapshots carry full purchase rows; item visibility does not imply
-- visibility of every linked purchase, so only 会計 / admin read them.
CREATE POLICY subsidy_item_filings_select ON public.subsidy_item_filings
  FOR SELECT TO authenticated
  USING ((SELECT public.is_accounting_or_admin()) AND NOT (SELECT public.is_tier7()));
CREATE POLICY visibility_subsidy_item_filings_select ON public.subsidy_item_filings
  AS RESTRICTIVE FOR SELECT TO authenticated
  USING ((SELECT auth.uid()) IS NOT NULL AND (SELECT public.is_active_member()));
CREATE POLICY temp_password_gate_subsidy_item_filings ON public.subsidy_item_filings
  AS RESTRICTIVE FOR ALL TO authenticated
  USING (NOT (SELECT public.password_change_pending()))
  WITH CHECK (NOT (SELECT public.password_change_pending()));

CREATE FUNCTION private.guard_subsidy_item_filings_immutable()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  RAISE EXCEPTION 'subsidy_filing_immutable' USING ERRCODE = '42501';
END;
$$;

ALTER FUNCTION private.guard_subsidy_item_filings_immutable() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.guard_subsidy_item_filings_immutable()
  FROM PUBLIC, anon, authenticated, service_role;

-- Every caller, trusted code included.
CREATE TRIGGER subsidy_item_filings_immutable
  BEFORE UPDATE OR DELETE ON public.subsidy_item_filings
  FOR EACH ROW EXECUTE FUNCTION private.guard_subsidy_item_filings_immutable();
CREATE TRIGGER subsidy_item_filings_no_truncate
  BEFORE TRUNCATE ON public.subsidy_item_filings
  FOR EACH STATEMENT EXECUTE FUNCTION private.guard_subsidy_item_filings_immutable();

-- ---------------------------------------------------------------------------
-- 3.2 Filing freeze guard on subsidy_items (every caller)
-- ---------------------------------------------------------------------------

CREATE FUNCTION private.guard_subsidy_items_filing_freeze()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  -- Status moves only through set_subsidy_status (PR2c, PR4 S4); remarks stay
  -- editable (G6); version, purchase_revision and updated_at are managed by
  -- the database; filing_locked is one-way through PR4 S5.
  IF OLD.filing_locked
    AND (pg_catalog.to_jsonb(NEW) - ARRAY['status', 'remarks', 'version',
           'purchase_revision', 'updated_at', 'filing_locked'])
      IS DISTINCT FROM
        (pg_catalog.to_jsonb(OLD) - ARRAY['status', 'remarks', 'version',
           'purchase_revision', 'updated_at', 'filing_locked'])
  THEN
    RAISE EXCEPTION 'subsidy_item_filing_locked' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;

ALTER FUNCTION private.guard_subsidy_items_filing_freeze() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.guard_subsidy_items_filing_freeze()
  FROM PUBLIC, anon, authenticated, service_role;

-- Name order: after a_guard_subsidy_items_status_write, before the PR4
-- ledger-mode guard and zz_subsidy_items_version.
CREATE TRIGGER guard_subsidy_items_filing_freeze
  BEFORE UPDATE ON public.subsidy_items
  FOR EACH ROW EXECUTE FUNCTION private.guard_subsidy_items_filing_freeze();

-- ---------------------------------------------------------------------------
-- 4.4 Purchase evidence of one linked item
-- ---------------------------------------------------------------------------

-- Aggregates over the item's purchase links. Counts other than
-- purchase_link_count consider live transactions only. live_purchase_count
-- (live, non-rejected) is internal and never returned to API callers.
CREATE FUNCTION private.subsidy_linked_receipt_evidence(p_item_id uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  WITH purchase AS (
    SELECT l.allocated_amount, t.deleted_at, t.approval_status, t.transaction_kind,
      t.amount, t.receipt_url,
      private.subsidy_purchase_is_confirmed(t.approval_status, t.approved_by, t.approved_at) AS confirmed
    FROM public.subsidy_item_links AS l
    JOIN public.transactions AS t ON t.id = l.transaction_id
    WHERE l.subsidy_item_id = p_item_id AND l.role = 'purchase'
  ), agg AS (
    SELECT
      count(*) AS purchase_link_count,
      count(*) FILTER (WHERE p.deleted_at IS NULL AND p.confirmed) AS confirmed_count,
      COALESCE(sum(p.allocated_amount::bigint) FILTER (WHERE p.deleted_at IS NULL AND p.confirmed), 0)::bigint
        AS confirmed_total,
      count(*) FILTER (WHERE p.deleted_at IS NULL AND p.approval_status = 'pending') AS pending_count,
      count(*) FILTER (
        WHERE p.deleted_at IS NULL
          AND p.approval_status <> 'rejected'
          AND NOT (
            p.confirmed
            AND p.transaction_kind = 'expense'
            AND p.amount < 0
            AND NULLIF(pg_catalog.btrim(COALESCE(p.receipt_url, '')), '') IS NOT NULL
          )
      ) AS invalid_count,
      count(*) FILTER (WHERE p.deleted_at IS NULL AND p.approval_status = 'rejected') AS rejected_count,
      count(*) FILTER (WHERE p.deleted_at IS NULL AND p.approval_status <> 'rejected') AS live_purchase_count
    FROM purchase AS p
  )
  SELECT pg_catalog.jsonb_build_object(
    'purchase_link_count', agg.purchase_link_count,
    'confirmed_count', agg.confirmed_count,
    'confirmed_total', agg.confirmed_total,
    'pending_count', agg.pending_count,
    'invalid_count', agg.invalid_count,
    'rejected_count', agg.rejected_count,
    'requested_amount', si.requested_amount,
    'approved_amount', si.approved_amount,
    'partial_purchase', agg.confirmed_total < COALESCE(si.requested_amount, 0)::bigint,
    'live_purchase_count', agg.live_purchase_count
  )
  FROM agg
  CROSS JOIN public.subsidy_items AS si
  WHERE si.id = p_item_id;
$$;

-- PR5 combined receipt confirmation, now sharing the evidence helper.
-- Behaviour, errors and result shape are unchanged.
CREATE OR REPLACE FUNCTION private.confirm_linked_item_receipt(p_item_id uuid, p_partial_confirmed boolean)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_item public.subsidy_items%ROWTYPE;
  v_evidence jsonb;
  v_confirmed_count bigint;
  v_pending_count bigint;
  v_invalid_count bigint;
  v_confirmed_total bigint;
  v_version integer;
BEGIN
  SELECT si.* INTO v_item
  FROM public.subsidy_items AS si
  WHERE si.id = p_item_id
  FOR UPDATE;
  IF NOT FOUND OR v_item.deleted_at IS NOT NULL THEN
    RAISE EXCEPTION 'subsidy_item_not_found' USING ERRCODE = 'P0002';
  END IF;
  IF private.subsidy_purchase_item_frozen(v_item.id, v_item.status, v_item.filing_locked) THEN
    RAISE EXCEPTION 'subsidy_purchase_locked' USING ERRCODE = '42501';
  END IF;
  IF v_item.ledger_mode IS DISTINCT FROM 'linked' OR v_item.status IS DISTINCT FROM 'approved' THEN
    RAISE EXCEPTION 'subsidy_purchase_state_invalid' USING ERRCODE = '22023';
  END IF;

  v_evidence := private.subsidy_linked_receipt_evidence(p_item_id);
  v_confirmed_count := (v_evidence ->> 'confirmed_count')::bigint;
  v_pending_count := (v_evidence ->> 'pending_count')::bigint;
  v_invalid_count := (v_evidence ->> 'invalid_count')::bigint;
  v_confirmed_total := (v_evidence ->> 'confirmed_total')::bigint;

  IF v_confirmed_count = 0 OR v_pending_count > 0 OR v_invalid_count > 0 THEN
    RAISE EXCEPTION 'subsidy_purchase_confirmation_incomplete' USING ERRCODE = '22023';
  END IF;
  IF v_confirmed_total < v_item.requested_amount AND p_partial_confirmed IS NOT TRUE THEN
    RAISE EXCEPTION 'subsidy_purchase_partial_confirmation_required' USING ERRCODE = '22023';
  END IF;

  -- Status and purchase revision change in one UPDATE: one version bump.
  UPDATE public.subsidy_items AS si
  SET status = 'receipt_received',
      purchase_revision = si.purchase_revision + 1,
      updated_at = pg_catalog.now()
  WHERE si.id = p_item_id
  RETURNING si.version INTO v_version;

  RETURN pg_catalog.jsonb_build_object(
    'subsidy_item_id', p_item_id,
    'partial_purchase_confirmed', COALESCE(p_partial_confirmed, false),
    'confirmed_total', v_confirmed_total,
    'requested_amount', v_item.requested_amount,
    'version', v_version
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- 4.3 Linked transition classifier (pure; the legacy classifier is untouched)
-- ---------------------------------------------------------------------------

CREATE FUNCTION private.classify_linked_subsidy_status(
  p_id uuid,
  p_from public.subsidy_status,
  p_to public.subsidy_status,
  p_version integer,
  p_filing_locked boolean,
  p_approved_amount integer,
  p_requested_approved_amount integer,
  p_reason text,
  p_is_past_year boolean,
  p_is_admin boolean,
  p_partial_purchase_confirmed boolean,
  p_evidence jsonb,
  p_grant_link_count bigint,
  p_filing_count bigint,
  p_next_filing_no integer
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  c_pre_approval CONSTANT public.subsidy_status[] := ARRAY[
    'pending', 'accounting_received', 'application_in_progress', 'rejected',
    'application_rejected'
  ]::public.subsidy_status[];
  c_reopen_targets CONSTANT public.subsidy_status[] := ARRAY[
    'pending', 'accounting_received', 'application_in_progress', 'application_rejected'
  ]::public.subsidy_status[];
  v_is_noop boolean := p_from = p_to;
  v_is_real_change boolean := p_from IS DISTINCT FROM p_to;
  v_class text;
  v_class_blocker text;
  v_reason_required boolean := false;
  v_effective_approved_amount integer := COALESCE(p_requested_approved_amount, p_approved_amount);
  v_purchase_link_count bigint := COALESCE((p_evidence ->> 'purchase_link_count')::bigint, 0);
  v_confirmed_count bigint := COALESCE((p_evidence ->> 'confirmed_count')::bigint, 0);
  v_pending_count bigint := COALESCE((p_evidence ->> 'pending_count')::bigint, 0);
  v_invalid_count bigint := COALESCE((p_evidence ->> 'invalid_count')::bigint, 0);
  v_live_purchase_count bigint := COALESCE((p_evidence ->> 'live_purchase_count')::bigint, 0);
  v_partial boolean := COALESCE((p_evidence ->> 'partial_purchase')::boolean, false);
  v_evidence_required boolean;
  v_ack_required boolean;
  v_evidence_missing boolean;
  v_ack_missing boolean;
  v_is_skip boolean;
  v_evidence_consult boolean := false;
  v_files boolean;
  v_blockers jsonb := '[]'::jsonb;
  v_warnings jsonb := '[]'::jsonb;
  v_can_execute boolean;
BEGIN
  -- Purchase evidence is needed for every entry into a receipt stage. The
  -- partial acknowledgement is needed unless the source is receipt_received,
  -- where it was given at entry (evidence cannot change while there).
  v_evidence_required := v_is_real_change
    AND p_to IN ('receipt_received', 'receipt_submitted');
  v_ack_required := v_evidence_required AND v_partial AND p_from <> 'receipt_received';
  v_evidence_missing := v_evidence_required
    AND (v_confirmed_count = 0 OR v_pending_count > 0 OR v_invalid_count > 0);
  v_ack_missing := v_ack_required AND p_partial_purchase_confirmed IS NOT TRUE;
  v_is_skip := (p_from, p_to) IN (
    ('approved'::public.subsidy_status, 'receipt_submitted'::public.subsidy_status),
    ('unexecuted'::public.subsidy_status, 'receipt_received'::public.subsidy_status),
    ('unexecuted'::public.subsidy_status, 'receipt_submitted'::public.subsidy_status)
  );

  -- PR2 precedence (no-op, forbidden non-A -> R), then overlays O1-O7.
  IF v_is_noop THEN
    v_class := 'allow';
  ELSIF p_to = 'rejected' AND p_from <> 'accounting_received' THEN
    v_class := 'forbidden';
    v_class_blocker := 'subsidy_rejected_from_invalid';
  ELSIF COALESCE(p_grant_link_count, 0) > 0 THEN
    -- O1: grants belong to PR7.
    v_class := 'consult';
    v_class_blocker := 'linked_lifecycle_not_available';
  ELSIF p_filing_locked AND p_to = ANY (c_pre_approval) THEN
    -- O2: already submitted to the support office.
    v_class := 'consult';
    v_class_blocker := 'subsidy_transition_consult_required';
  ELSIF p_filing_locked AND p_to = 'approved'
    AND p_requested_approved_amount IS NOT NULL
    AND p_requested_approved_amount IS DISTINCT FROM p_approved_amount
  THEN
    -- O3: the approved amount was already reported.
    v_class := 'consult';
    v_class_blocker := 'subsidy_transition_consult_required';
  ELSIF p_from = 'paid' OR p_to = 'paid' THEN
    -- O4
    v_class := 'consult';
    v_class_blocker := 'linked_lifecycle_not_available';
  ELSIF p_from = ANY (c_pre_approval) AND p_to IN ('receipt_received', 'receipt_submitted') THEN
    -- O5: purchases can only be linked at approved (PR5 Q2 = A).
    v_class := 'consult';
    v_class_blocker := 'subsidy_transition_consult_required';
  ELSIF p_to = 'pending' AND v_purchase_link_count > 0 THEN
    -- O6: PR6 Q3 = A.
    v_class := 'consult';
    v_class_blocker := 'subsidy_transition_consult_required';
  ELSIF (p_from, p_to) IN (
    ('pending'::public.subsidy_status, 'accounting_received'::public.subsidy_status),
    ('accounting_received'::public.subsidy_status, 'application_in_progress'::public.subsidy_status),
    ('accounting_received'::public.subsidy_status, 'rejected'::public.subsidy_status),
    ('application_in_progress'::public.subsidy_status, 'application_rejected'::public.subsidy_status),
    ('application_in_progress'::public.subsidy_status, 'approved'::public.subsidy_status),
    ('approved'::public.subsidy_status, 'receipt_received'::public.subsidy_status),
    ('approved'::public.subsidy_status, 'unexecuted'::public.subsidy_status),
    ('receipt_received'::public.subsidy_status, 'receipt_submitted'::public.subsidy_status),
    ('receipt_received'::public.subsidy_status, 'unexecuted'::public.subsidy_status)
  ) THEN
    v_class := 'allow';
  ELSIF p_from = 'receipt_submitted' AND p_to = ANY (c_pre_approval) THEN
    -- Base matrix S row (an S item is filing-locked in practice; O2).
    v_class := 'consult';
    v_class_blocker := 'subsidy_transition_consult_required';
  ELSE
    v_class := 'warn';
  END IF;

  -- Skips into receipt stages without evidence are consult (PR2 legacy rule).
  IF v_class IN ('allow', 'warn') AND v_is_skip AND (v_evidence_missing OR v_ack_missing) THEN
    v_class := 'consult';
    v_class_blocker := 'subsidy_transition_consult_required';
    v_evidence_consult := true;
  END IF;

  IF v_is_real_change AND v_class NOT IN ('consult', 'forbidden') THEN
    v_reason_required := v_class = 'warn'
      OR p_to = 'unexecuted'
      OR (p_from = 'accounting_received' AND p_to = 'rejected')
      OR (p_from = 'application_in_progress' AND p_to = 'application_rejected')
      OR (p_is_past_year AND p_is_admin);
  END IF;

  IF v_class_blocker IS NOT NULL AND NOT v_is_noop THEN
    v_blockers := v_blockers || pg_catalog.jsonb_build_array(
      pg_catalog.jsonb_build_object('code', v_class_blocker, 'field', NULL)
    );
  END IF;

  IF (v_class NOT IN ('consult', 'forbidden') OR v_evidence_consult) AND v_is_real_change THEN
    IF p_to = 'approved' AND v_effective_approved_amount IS NULL THEN
      v_blockers := v_blockers || pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object('code', 'subsidy_approved_amount_required', 'field', 'approved_amount')
      );
    END IF;
    IF v_evidence_missing THEN
      v_blockers := v_blockers || pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object('code', 'subsidy_purchase_confirmation_incomplete', 'field', NULL)
      );
    END IF;
    IF v_ack_missing THEN
      v_blockers := v_blockers || pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object('code', 'subsidy_purchase_partial_confirmation_required',
          'field', 'partial_purchase_confirmed')
      );
    END IF;
    IF v_reason_required AND NULLIF(pg_catalog.btrim(COALESCE(p_reason, '')), '') IS NULL THEN
      v_blockers := v_blockers || pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object('code', 'subsidy_reason_required', 'field', 'reason')
      );
    END IF;
  END IF;

  v_can_execute := v_class IN ('allow', 'warn') AND pg_catalog.jsonb_array_length(v_blockers) = 0;
  v_files := v_is_real_change AND p_to = 'receipt_submitted' AND v_class IN ('allow', 'warn');

  IF v_is_real_change THEN
    IF v_purchase_link_count > 0 THEN
      v_warnings := v_warnings || pg_catalog.jsonb_build_array('linked_purchases_preserved');
    END IF;
    IF p_to IN ('receipt_received', 'receipt_submitted') AND v_partial THEN
      v_warnings := v_warnings || pg_catalog.jsonb_build_array('partial_purchase');
    END IF;
    IF p_to = 'receipt_submitted' AND NOT p_filing_locked THEN
      v_warnings := v_warnings || pg_catalog.jsonb_build_array('filing_lock_set');
    END IF;
    IF p_to = 'receipt_submitted' THEN
      v_warnings := v_warnings || pg_catalog.jsonb_build_array('filing_snapshot_recorded');
    END IF;
    IF p_filing_locked AND p_to <> 'receipt_submitted' THEN
      v_warnings := v_warnings || pg_catalog.jsonb_build_array('filing_lock_retained');
    END IF;
    IF p_to = 'unexecuted' AND v_live_purchase_count > 0 THEN
      v_warnings := v_warnings || pg_catalog.jsonb_build_array('linked_purchases_counted_as_group_expense');
    END IF;
    IF p_to = 'unexecuted' AND v_pending_count > 0 THEN
      v_warnings := v_warnings || pg_catalog.jsonb_build_array('linked_pending_purchases_remain');
    END IF;
    IF p_to = ANY (c_reopen_targets) THEN
      v_warnings := v_warnings || pg_catalog.jsonb_build_array('reopen_item');
    END IF;
  END IF;

  RETURN pg_catalog.jsonb_build_object(
    'schema_version', 1,
    'id', p_id,
    'ledger_mode', 'linked',
    'from', p_from,
    'to', p_to,
    'version', p_version,
    'result_version', p_version + CASE WHEN v_can_execute AND v_is_real_change THEN 1 ELSE 0 END,
    'class', v_class,
    'can_execute', v_can_execute,
    'dry_run', true,
    'applied', false,
    'idempotent', v_is_noop,
    'reason_required', v_reason_required,
    'effective_approved_amount', v_effective_approved_amount,
    'effects', pg_catalog.jsonb_build_object(
      'transactions', 'unchanged',
      'amount_fields', 'preserved',
      'receipt_fields', 'preserved',
      'filing_locked_before', p_filing_locked,
      'filing_locked_after', p_filing_locked OR v_files,
      'legacy_ledger_may_change', false,
      'filing_snapshot', CASE WHEN v_files THEN 'created' ELSE 'none' END
    ),
    'warnings', v_warnings,
    'blockers', v_blockers,
    'linked', pg_catalog.jsonb_build_object(
      'purchase_link_count', v_purchase_link_count,
      'confirmed_count', v_confirmed_count,
      'confirmed_total', COALESCE((p_evidence ->> 'confirmed_total')::bigint, 0),
      'pending_count', v_pending_count,
      'invalid_count', v_invalid_count,
      'rejected_count', COALESCE((p_evidence ->> 'rejected_count')::bigint, 0),
      'requested_amount', (p_evidence ->> 'requested_amount')::integer,
      'approved_amount', p_approved_amount,
      'partial_purchase', v_partial,
      'partial_acknowledgement_required', v_ack_required,
      'grant_link_count', COALESCE(p_grant_link_count, 0),
      'filing_count', COALESCE(p_filing_count, 0),
      'next_filing_no', p_next_filing_no
    )
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- 3.1 Filing snapshot (built only from rows locked by the caller)
-- ---------------------------------------------------------------------------

CREATE FUNCTION private.subsidy_linked_filing_snapshot(
  p_item public.subsidy_items,
  p_confirmed_total bigint,
  p_partial_purchase boolean,
  p_partial_purchase_confirmed boolean,
  p_previous_filing_id uuid
)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT pg_catalog.jsonb_build_object(
    'schema_version', 1,
    'item', pg_catalog.jsonb_build_object(
      'id', p_item.id,
      'name', p_item.name,
      'category', p_item.category,
      'term', p_item.term,
      'expense_type', p_item.expense_type,
      'income_type', p_item.income_type,
      'accounting_group_id', p_item.accounting_group_id,
      'fiscal_year_id', p_item.fiscal_year_id,
      'applicant_id', p_item.applicant_id,
      'requested_amount', p_item.requested_amount,
      'approved_amount', p_item.approved_amount,
      'usage_period', p_item.usage_period,
      'remarks', p_item.remarks,
      'status_before', p_item.status,
      'version_before', p_item.version
    ),
    'purchases', COALESCE((
      SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
          'transaction_id', t.id,
          'transaction_version', t.version,
          'date', t.date,
          'fiscal_year_id', t.fiscal_year_id,
          'amount', pg_catalog.abs(t.amount::bigint),
          'description', t.description,
          'receipt_url', t.receipt_url,
          'approval_status', t.approval_status,
          'approved_by', t.approved_by,
          'approved_at', t.approved_at,
          'created_by', t.created_by,
          'financial_account_id', t.financial_account_id,
          'allocated_amount', l.allocated_amount,
          'actual_quantity', l.actual_quantity,
          'actual_unit_price', l.actual_unit_price,
          'purchase_note', l.purchase_note
        ) ORDER BY t.id)
      FROM public.subsidy_item_links AS l
      JOIN public.transactions AS t ON t.id = l.transaction_id
      WHERE l.subsidy_item_id = p_item.id
        AND l.role = 'purchase'
        AND t.deleted_at IS NULL
        AND t.transaction_kind = 'expense'
        AND t.amount < 0
        AND private.subsidy_purchase_is_confirmed(t.approval_status, t.approved_by, t.approved_at)
    ), '[]'::jsonb),
    'totals', pg_catalog.jsonb_build_object(
      'confirmed_purchase_total', p_confirmed_total,
      'requested_amount', p_item.requested_amount,
      'approved_amount', p_item.approved_amount,
      'partial_purchase', p_partial_purchase,
      'partial_purchase_confirmed', p_partial_purchase_confirmed
    ),
    'previous_filing_id', p_previous_filing_id
  );
$$;

-- ---------------------------------------------------------------------------
-- 4.1 set_subsidy_status: one overload with a defaulted trailing parameter
-- ---------------------------------------------------------------------------

DROP FUNCTION public.set_subsidy_status(
  uuid, public.subsidy_status, integer, public.subsidy_status, text, integer, boolean
);

CREATE FUNCTION public.set_subsidy_status(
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
          'partial_purchase_confirmed', p_partial_purchase_confirmed,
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

-- ---------------------------------------------------------------------------
-- 5. correct_linked_purchase_allocation (admin-only, refunded purchases)
-- ---------------------------------------------------------------------------

CREATE FUNCTION public.correct_linked_purchase_allocation(
  p_transaction_id uuid,
  p_expected_tx_version integer,
  p_allocations jsonb,
  p_expected_items jsonb,
  p_reason text,
  p_dry_run boolean
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_actor uuid;
  v_is_admin boolean;
  v_allocations jsonb;
  v_expected jsonb;
  v_reason text;
  v_tx public.transactions%ROWTYPE;
  v_current jsonb;
  v_union uuid[];
  v_changed uuid[];
  v_kept_changed uuid[];
  v_added uuid[];
  v_self_involved boolean;
  v_receipt_total bigint;
  v_totals jsonb;
  v_preview jsonb;
  v_noop boolean;
  v_version integer;
  v_items jsonb;
  v_items_before jsonb;
  v_result jsonb;
BEGIN
  BEGIN
    SELECT actor.actor_id, actor.is_admin
    INTO v_actor, v_is_admin
    FROM private.subsidy_purchase_actor() AS actor;
    IF NOT v_is_admin THEN
      RAISE EXCEPTION 'subsidy_purchase_permission_denied' USING ERRCODE = '42501';
    END IF;

    IF p_transaction_id IS NULL OR p_expected_tx_version IS NULL OR p_expected_tx_version <= 0
      OR p_dry_run IS NULL
      OR p_allocations IS NULL OR pg_catalog.jsonb_typeof(p_allocations) IS DISTINCT FROM 'array'
    THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
    -- An empty set (unlink all) is valid here and only here.
    IF pg_catalog.jsonb_array_length(p_allocations) = 0 THEN
      v_allocations := '[]'::jsonb;
    ELSE
      v_allocations := private.subsidy_purchase_parse_allocations(p_allocations);
    END IF;
    v_expected := private.subsidy_purchase_parse_expected(p_expected_items);
    v_reason := private.subsidy_purchase_parse_reason(p_reason);
    IF v_reason IS NULL THEN
      RAISE EXCEPTION 'subsidy_reason_required' USING ERRCODE = '22023';
    END IF;

    SELECT t.* INTO v_tx
    FROM public.transactions AS t
    WHERE t.id = p_transaction_id
    FOR UPDATE;
    IF NOT FOUND OR NOT private.subsidy_purchase_tx_visible(
      v_tx.created_by, v_tx.accounting_group_id, v_tx.deleted_at, v_actor, v_is_admin
    ) OR v_tx.transaction_kind IS DISTINCT FROM 'expense'
      OR v_tx.amount >= 0
      OR NOT EXISTS (
        SELECT 1 FROM public.subsidy_item_links AS l
        WHERE l.transaction_id = v_tx.id AND l.role = 'purchase'
      )
      OR EXISTS (
        SELECT 1 FROM public.subsidy_item_links AS l
        WHERE l.transaction_id = v_tx.id AND l.role = 'grant'
      )
    THEN
      RAISE EXCEPTION 'subsidy_purchase_not_found' USING ERRCODE = 'P0002';
    END IF;
    IF NOT public.can_file_into_group(v_tx.accounting_group_id) THEN
      RAISE EXCEPTION 'subsidy_group_filing_denied' USING ERRCODE = '42501';
    END IF;
    -- Other approval states are changed through the PR5 RPCs.
    IF v_tx.approval_status IS DISTINCT FROM 'refunded' THEN
      RAISE EXCEPTION 'subsidy_purchase_state_invalid' USING ERRCODE = '22023';
    END IF;
    IF v_tx.version IS DISTINCT FROM p_expected_tx_version THEN
      RAISE EXCEPTION 'subsidy_purchase_conflict' USING ERRCODE = '55000';
    END IF;

    v_current := private.subsidy_purchase_current_allocations(v_tx.id);
    v_union := ARRAY(
      SELECT DISTINCT ids.id
      FROM pg_catalog.unnest(
        private.subsidy_purchase_allocation_ids(v_current)
        || private.subsidy_purchase_allocation_ids(v_allocations)
      ) AS ids(id)
      ORDER BY ids.id
    );
    PERFORM private.subsidy_purchase_lock_items(v_union, v_actor, v_is_admin);
    IF private.subsidy_purchase_current_allocations(v_tx.id) IS DISTINCT FROM v_current THEN
      RAISE EXCEPTION 'subsidy_purchase_conflict' USING ERRCODE = '55000';
    END IF;
    PERFORM private.subsidy_purchase_check_expected(v_expected, v_union);

    -- Q2 = B: self-correction is allowed and flagged.
    v_self_involved := v_tx.created_by IS NOT DISTINCT FROM v_actor
      OR EXISTS (
        SELECT 1 FROM public.subsidy_items AS si
        WHERE si.id = ANY (v_union) AND si.applicant_id IS NOT DISTINCT FROM v_actor
      );

    v_changed := private.subsidy_purchase_changed_item_ids(v_current, v_allocations);
    v_noop := pg_catalog.cardinality(v_changed) = 0;

    IF NOT v_noop THEN
      -- D6: a live, non-rejected grant on any affected item blocks until PR7.
      IF EXISTS (
        SELECT 1
        FROM public.subsidy_item_links AS gl
        JOIN public.transactions AS gt ON gt.id = gl.transaction_id
        WHERE gl.subsidy_item_id = ANY (v_union)
          AND gl.role = 'grant'
          AND gt.deleted_at IS NULL
          AND gt.approval_status <> 'rejected'
      ) THEN
        RAISE EXCEPTION 'subsidy_purchase_locked' USING ERRCODE = '42501';
      END IF;
      -- Frozen items -> subsidy_purchase_locked; receipt_received -> consult.
      PERFORM private.subsidy_purchase_assert_items_mutable(v_union);

      v_kept_changed := ARRAY(
        SELECT ids.id FROM pg_catalog.unnest(v_changed) AS ids(id)
        INTERSECT
        SELECT ids.id FROM pg_catalog.unnest(private.subsidy_purchase_allocation_ids(v_allocations)) AS ids(id)
      );
      IF pg_catalog.cardinality(v_kept_changed) > 0 THEN
        PERFORM private.subsidy_purchase_assert_items_allocatable(v_kept_changed, v_tx.accounting_group_id);
      END IF;
      v_added := ARRAY(
        SELECT ids.id FROM pg_catalog.unnest(private.subsidy_purchase_allocation_ids(v_allocations)) AS ids(id)
        EXCEPT
        SELECT ids.id FROM pg_catalog.unnest(private.subsidy_purchase_allocation_ids(v_current)) AS ids(id)
      );
      IF pg_catalog.cardinality(v_added) > 0 AND NOT private.subsidy_linked_ledger_enabled() THEN
        RAISE EXCEPTION 'subsidy_linked_feature_disabled' USING ERRCODE = '42501';
      END IF;
      IF private.subsidy_purchase_allocation_total(v_allocations) > pg_catalog.abs(v_tx.amount::bigint) THEN
        RAISE EXCEPTION 'subsidy_purchase_allocation_exceeded' USING ERRCODE = '22023';
      END IF;
    END IF;

    -- Per-item confirmed purchase totals before and after. The target is a
    -- live refunded expense, so its allocation counts as confirmed.
    v_receipt_total := pg_catalog.abs(v_tx.amount::bigint);
    SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
        'id', item.id,
        'status', item.status,
        'confirmed_total_before', item.before_total,
        'confirmed_total_after', item.after_total,
        'warnings', CASE
          WHEN item.after_total = 0 THEN '["item_without_confirmed_purchase"]'::jsonb
          WHEN item.after_total < item.requested_amount
            AND item.before_total >= item.requested_amount
            THEN '["item_now_below_requested_amount"]'::jsonb
          ELSE '[]'::jsonb
        END
      ) ORDER BY item.id), '[]'::jsonb)
    INTO v_totals
    FROM (
      SELECT si.id, si.status, COALESCE(si.requested_amount, 0)::bigint AS requested_amount,
        (private.subsidy_linked_receipt_evidence(si.id) ->> 'confirmed_total')::bigint AS before_total,
        (private.subsidy_linked_receipt_evidence(si.id) ->> 'confirmed_total')::bigint
          - COALESCE((SELECT (cur.value ->> 'allocated_amount')::bigint
                      FROM pg_catalog.jsonb_array_elements(v_current) AS cur(value)
                      WHERE (cur.value ->> 'subsidy_item_id')::uuid = si.id), 0)
          + COALESCE((SELECT (nxt.value ->> 'allocated_amount')::bigint
                      FROM pg_catalog.jsonb_array_elements(v_allocations) AS nxt(value)
                      WHERE (nxt.value ->> 'subsidy_item_id')::uuid = si.id), 0)
          AS after_total
      FROM public.subsidy_items AS si
      WHERE si.id = ANY (v_union)
    ) AS item;

    v_preview := pg_catalog.jsonb_build_object(
      'allocations_before', v_current,
      'allocations_after', v_allocations,
      'unallocated_before', v_receipt_total - private.subsidy_purchase_allocation_total(v_current),
      'unallocated_after', v_receipt_total - private.subsidy_purchase_allocation_total(v_allocations),
      'items', v_totals
    );

    IF v_noop OR p_dry_run THEN
      -- No writes and no audit. A dry-run reports the projected versions.
      v_items := CASE WHEN v_noop
        THEN private.subsidy_purchase_item_states(v_union)
        ELSE (
          SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
              'id', si.id, 'status', si.status,
              'version', si.version + CASE WHEN si.id = ANY (v_changed) THEN 1 ELSE 0 END
            ) ORDER BY si.id), '[]'::jsonb)
          FROM public.subsidy_items AS si
          WHERE si.id = ANY (v_union)
        )
      END;
      v_result := private.subsidy_purchase_result(
        'correct_linked_purchase_allocation', v_tx.id,
        v_tx.version + CASE WHEN v_noop THEN 0 ELSE 1 END,
        v_tx.approval_status, v_items, v_noop, v_tx.receipt_url, v_tx.receipt_url
      );
      RETURN v_result || pg_catalog.jsonb_build_object(
        'dry_run', p_dry_run,
        'applied', false,
        'self_involved', v_self_involved,
        'preview', v_preview
      );
    END IF;

    v_items_before := private.subsidy_purchase_item_states(v_union);
    PERFORM private.subsidy_purchase_apply_allocations(v_tx.id, v_current, v_allocations, v_actor);

    -- Only the purchase revision moves: one version bump. Content, amount,
    -- receipt, wallet and approval fields are never touched.
    UPDATE public.transactions AS t
    SET subsidy_purchase_revision = t.subsidy_purchase_revision + 1,
        updated_at = pg_catalog.now()
    WHERE t.id = v_tx.id
    RETURNING t.version INTO v_version;

    PERFORM private.subsidy_purchase_bump_items(v_changed);
    v_items := private.subsidy_purchase_item_states(v_union);

    PERFORM private.subsidy_purchase_audit(
      'correct_linked_purchase_allocation', v_tx.id, 'UPDATE', v_actor,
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
        'reason', v_reason,
        'correction', true,
        'self_involved', v_self_involved,
        'allocations_before', v_current,
        'allocations_after', v_allocations,
        'affected_item_ids', pg_catalog.to_jsonb(v_changed),
        'items_before', v_items_before,
        'items_after', v_items,
        'confirmed_totals', (
          SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
              'id', entry.value -> 'id',
              'confirmed_total_before', entry.value -> 'confirmed_total_before',
              'confirmed_total_after', entry.value -> 'confirmed_total_after'
            ) ORDER BY entry.value ->> 'id'), '[]'::jsonb)
          FROM pg_catalog.jsonb_array_elements(v_totals) AS entry(value)
        )
      )
    );

    v_result := private.subsidy_purchase_result(
      'correct_linked_purchase_allocation', v_tx.id, v_version, v_tx.approval_status,
      v_items, false, v_tx.receipt_url, v_tx.receipt_url
    );
    RETURN v_result || pg_catalog.jsonb_build_object(
      'dry_run', false,
      'applied', true,
      'self_involved', v_self_involved,
      'preview', v_preview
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
$$;

-- ---------------------------------------------------------------------------
-- 3.3 Receipt retention: filing receipt paths count as references.
-- The live definition with two changes (lock list, filings reference).
-- CREATE OR REPLACE keeps the owner and the service_role-only ACL.
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.claim_receipt_cleanup(p_path text, p_owner_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF p_owner_id IS NULL OR NOT pg_catalog.starts_with(p_path, p_owner_id::text || '/')
    OR p_path !~ '^[a-zA-Z0-9._/-]+$' OR pg_catalog.strpos(p_path, '..') > 0 THEN
    RETURN false;
  END IF;
  -- Block record writers while checking and claiming. The write trigger below
  -- rejects a claimed path after these locks are released, including direct API writes.
  LOCK TABLE public.transactions, public.subsidy_items, public.audit_logs,
    public.subsidy_item_filings IN SHARE MODE;
  IF EXISTS (SELECT 1 FROM public.transactions WHERE public.receipt_reference_name(receipt_url) = p_path)
    OR EXISTS (SELECT 1 FROM public.subsidy_items
      WHERE public.receipt_reference_name(receipt_url) = p_path OR public.receipt_reference_name(evidence_url) = p_path)
    OR EXISTS (
      SELECT 1 FROM public.audit_logs a,
      LATERAL pg_catalog.jsonb_path_query(
        pg_catalog.jsonb_build_array(a.old_data, a.new_data),
        '$.** ? (@.type() == "object").keyvalue() ? (@.key == "receipt_url" || @.key == "evidence_url").value'
      ) AS ref(value)
      WHERE a.action IN ('DELETE', 'SOFT_DELETE')
        AND public.receipt_reference_name(ref.value #>> '{}') = p_path
    )
    OR EXISTS (
      SELECT 1 FROM public.subsidy_item_filings AS f,
      pg_catalog.unnest(f.receipt_paths) AS p(path)
      WHERE p.path = p_path
    ) THEN
    RETURN false;
  END IF;
  INSERT INTO public.receipt_cleanup_claims(path, owner_id) VALUES (p_path, p_owner_id)
  ON CONFLICT (path) DO NOTHING;
  RETURN true;
END;
$function$;

-- ---------------------------------------------------------------------------
-- Ownership and privileges
-- ---------------------------------------------------------------------------

ALTER FUNCTION private.subsidy_linked_receipt_evidence(uuid) OWNER TO postgres;
ALTER FUNCTION private.confirm_linked_item_receipt(uuid, boolean) OWNER TO postgres;
ALTER FUNCTION private.classify_linked_subsidy_status(
  uuid, public.subsidy_status, public.subsidy_status, integer, boolean, integer, integer,
  text, boolean, boolean, boolean, jsonb, bigint, bigint, integer
) OWNER TO postgres;
ALTER FUNCTION private.subsidy_linked_filing_snapshot(
  public.subsidy_items, bigint, boolean, boolean, uuid
) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.subsidy_linked_receipt_evidence(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.confirm_linked_item_receipt(uuid, boolean)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.classify_linked_subsidy_status(
  uuid, public.subsidy_status, public.subsidy_status, integer, boolean, integer, integer,
  text, boolean, boolean, boolean, jsonb, bigint, bigint, integer
) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.subsidy_linked_filing_snapshot(
  public.subsidy_items, bigint, boolean, boolean, uuid
) FROM PUBLIC, anon, authenticated, service_role;

ALTER FUNCTION public.set_subsidy_status(
  uuid, public.subsidy_status, integer, public.subsidy_status, text, integer, boolean, boolean
) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.set_subsidy_status(
  uuid, public.subsidy_status, integer, public.subsidy_status, text, integer, boolean, boolean
) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.set_subsidy_status(
  uuid, public.subsidy_status, integer, public.subsidy_status, text, integer, boolean, boolean
) TO authenticated;

ALTER FUNCTION public.correct_linked_purchase_allocation(
  uuid, integer, jsonb, jsonb, text, boolean
) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.correct_linked_purchase_allocation(
  uuid, integer, jsonb, jsonb, text, boolean
) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.correct_linked_purchase_allocation(
  uuid, integer, jsonb, jsonb, text, boolean
) TO authenticated;

ALTER FUNCTION public.claim_receipt_cleanup(text, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.claim_receipt_cleanup(text, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_receipt_cleanup(text, uuid) TO service_role;

DO $verify$
BEGIN
  IF (SELECT count(*) FROM pg_catalog.pg_proc AS p
      JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'set_subsidy_status') <> 1 THEN
    RAISE EXCEPTION 'exactly one set_subsidy_status overload must exist';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.system_config AS sc
    WHERE sc.key = 'subsidy_linked_ledger_enabled' AND sc.value IS DISTINCT FROM 'false'
  ) THEN
    RAISE EXCEPTION 'PR6a must not run with the linked ledger flag enabled';
  END IF;
END;
$verify$;

COMMIT;
