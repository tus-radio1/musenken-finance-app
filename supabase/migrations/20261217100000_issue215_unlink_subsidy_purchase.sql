-- Issue #215 PR B2 (database): remove every subsidy link of a 経費申請 so that
-- it becomes an ordinary expense (部費負担) again.
-- Design: .claude/docs/plans/issue-215-pr-b-applicant-link.md, addendum
-- section A.2 (Q5), with the user decisions of 2026-12-13.
--
-- New RPC public.unlink_subsidy_purchase(transaction, expected tx version,
-- expected items, reason). It is modelled on delete_linked_purchase (same
-- locks, same checks, same exception mapping) and is a dedicated operation
-- rather than an empty set for update_linked_purchase, which rejects empty
-- breakdowns by design.
--
-- Who may unlink what:
--   * the applicant (creator): their own PENDING 経費申請, and only when every
--     linked item is their own; no reason needed;
--   * 会計 / admin: a pending one, or a confirmed one (approved, or legacy
--     accepted / receipt_received with a recorded approver, as in the sibling
--     RPCs) with a reason. The approval is KEPT (audit approval_preserved =
--     true): removing links changes no amount, wallet or ledger row;
--   * refunded (精算済): refused (consult; admins use the existing
--     correct_linked_purchase_allocation); rejected: refused.
-- Item side (strictest item wins):
--   * 受付中 / 受付済 / 申請中 / 審査通過 / 却下 / 申請拒否: allowed;
--   * 未執行: refused until the item is reopened (consult);
--   * 領収書受領済: refused until the item is moved back (consult);
--   * 領収書提出済 / filing-locked / 受領済 / received grant: locked.
--
-- Effect: the purchase links disappear, the expense keeps its receipt, amount,
-- wallet and approval; exactly one transaction version bump, one revision bump
-- per affected item, one audit row. Like delete_linked_purchase the RPC does
-- not require the linked-ledger feature flag (removal must keep working with
-- the flag off), and the flag is deliberately NOT asserted below: production
-- runs with it enabled.
--
-- No table, column, index, policy or enum change.

BEGIN;

CREATE FUNCTION public.unlink_subsidy_purchase(
  p_transaction_id uuid,
  p_expected_tx_version integer,
  p_expected_items jsonb,
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_actor uuid;
  v_is_admin boolean;
  v_is_accounting boolean;
  v_privileged boolean;
  v_expected jsonb;
  v_reason text;
  v_tx public.transactions%ROWTYPE;
  v_current jsonb;
  v_ids uuid[];
  v_version integer;
  v_items jsonb;
  v_items_before jsonb;
BEGIN
  BEGIN
    SELECT actor.actor_id, actor.is_admin, actor.is_accounting
    INTO v_actor, v_is_admin, v_is_accounting
    FROM private.subsidy_purchase_actor() AS actor;
    v_privileged := v_is_admin OR v_is_accounting;

    IF p_transaction_id IS NULL OR p_expected_tx_version IS NULL OR p_expected_tx_version <= 0 THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
    v_expected := private.subsidy_purchase_parse_expected(p_expected_items);
    v_reason := private.subsidy_purchase_parse_reason(p_reason);

    -- Lock order of every purchase RPC: the transaction first, then its items
    -- in id order.
    SELECT t.* INTO v_tx
    FROM public.transactions AS t
    WHERE t.id = p_transaction_id
    FOR UPDATE;
    -- A repeated call finds no links and answers not-found; the app reloads.
    IF NOT FOUND OR NOT private.subsidy_purchase_tx_visible(
      v_tx.created_by, v_tx.accounting_group_id, v_tx.deleted_at, v_actor, v_is_admin
    ) OR NOT EXISTS (
      SELECT 1 FROM public.subsidy_item_links AS l
      WHERE l.transaction_id = v_tx.id AND l.role = 'purchase'
    ) THEN
      RAISE EXCEPTION 'subsidy_purchase_not_found' USING ERRCODE = 'P0002';
    END IF;
    IF NOT public.can_file_into_group(v_tx.accounting_group_id) THEN
      RAISE EXCEPTION 'subsidy_group_filing_denied' USING ERRCODE = '42501';
    END IF;
    IF v_tx.fiscal_year_id IS NULL THEN
      RAISE EXCEPTION 'subsidy_purchase_fiscal_year_invalid' USING ERRCODE = '22023';
    END IF;
    IF NOT v_is_admin AND NOT private.subsidy_purchase_year_is_current(v_tx.fiscal_year_id) THEN
      RAISE EXCEPTION 'subsidy_past_year_denied' USING ERRCODE = '42501';
    END IF;
    IF v_tx.version IS DISTINCT FROM p_expected_tx_version THEN
      RAISE EXCEPTION 'subsidy_purchase_conflict' USING ERRCODE = '55000';
    END IF;
    -- The owner gate follows the version check on purpose (as in
    -- link_existing_subsidy_purchase): an applicant who read the expense
    -- before 会計 decided it gets a conflict and reloads; with a fresh
    -- version the gate answers permission_denied.
    IF NOT v_privileged AND (
      v_tx.created_by IS DISTINCT FROM v_actor OR v_tx.approval_status <> 'pending'
    ) THEN
      RAISE EXCEPTION 'subsidy_purchase_permission_denied' USING ERRCODE = '42501';
    END IF;

    -- Q1 = A: a reimbursed purchase is never rewritten in place.
    IF v_tx.approval_status = 'refunded' THEN
      RAISE EXCEPTION 'subsidy_transition_consult_required' USING ERRCODE = '42501';
    END IF;
    -- Same notion of "confirmed" as link_existing / update / delete: approved,
    -- and legacy accepted / receipt_received with a recorded approver.
    IF NOT (
      v_tx.approval_status = 'pending'
      OR private.subsidy_purchase_is_confirmed(v_tx.approval_status, v_tx.approved_by, v_tx.approved_at)
    ) THEN
      RAISE EXCEPTION 'subsidy_purchase_state_invalid' USING ERRCODE = '22023';
    END IF;
    IF v_tx.approval_status <> 'pending' AND v_reason IS NULL THEN
      RAISE EXCEPTION 'subsidy_reason_required' USING ERRCODE = '22023';
    END IF;

    v_current := private.subsidy_purchase_current_allocations(v_tx.id);
    v_ids := private.subsidy_purchase_allocation_ids(v_current);
    PERFORM private.subsidy_purchase_lock_items(v_ids, v_actor, v_is_admin);
    -- Checked under the item locks, like link_existing_subsidy_purchase.
    IF NOT v_privileged AND EXISTS (
      SELECT 1 FROM public.subsidy_items AS si
      WHERE si.id = ANY (v_ids) AND si.applicant_id IS DISTINCT FROM v_actor
    ) THEN
      RAISE EXCEPTION 'subsidy_purchase_permission_denied' USING ERRCODE = '42501';
    END IF;
    IF private.subsidy_purchase_current_allocations(v_tx.id) IS DISTINCT FROM v_current THEN
      RAISE EXCEPTION 'subsidy_purchase_conflict' USING ERRCODE = '55000';
    END IF;
    PERFORM private.subsidy_purchase_check_expected(v_expected, v_ids);
    -- Filed / locked / paid / received grant -> locked; 領収書受領済 -> consult.
    PERFORM private.subsidy_purchase_assert_items_mutable(v_ids);
    -- 未執行 keeps its links for a later reopen; reopen first.
    IF EXISTS (
      SELECT 1 FROM public.subsidy_items AS si
      WHERE si.id = ANY (v_ids) AND si.status = 'unexecuted'
    ) THEN
      RAISE EXCEPTION 'subsidy_transition_consult_required' USING ERRCODE = '42501';
    END IF;
    -- Fail closed: only the working and rejected statuses remain.
    IF EXISTS (
      SELECT 1 FROM public.subsidy_items AS si
      WHERE si.id = ANY (v_ids)
        AND NOT (si.status = ANY (ARRAY[
          'pending', 'accounting_received', 'application_in_progress', 'approved',
          'rejected', 'application_rejected'
        ]::public.subsidy_status[]))
    ) THEN
      RAISE EXCEPTION 'subsidy_purchase_state_invalid' USING ERRCODE = '22023';
    END IF;
    PERFORM private.subsidy_purchase_assert_items_year(v_ids, v_is_admin);

    v_items_before := private.subsidy_purchase_item_states(v_ids);
    DELETE FROM public.subsidy_item_links AS l
    WHERE l.transaction_id = v_tx.id AND l.role = 'purchase';

    -- Content, wallet, creator, receipt and approval are preserved; only the
    -- purchase revision moves, giving exactly one version bump.
    UPDATE public.transactions AS t
    SET subsidy_purchase_revision = t.subsidy_purchase_revision + 1,
        updated_at = pg_catalog.now()
    WHERE t.id = v_tx.id
    RETURNING t.version INTO v_version;

    PERFORM private.subsidy_purchase_bump_items(v_ids);
    v_items := private.subsidy_purchase_item_states(v_ids);

    PERFORM private.subsidy_purchase_audit(
      'unlink_subsidy_purchase', v_tx.id, 'UPDATE', v_actor,
      pg_catalog.jsonb_build_object(
        'transaction_version', v_tx.version,
        'approval_status', v_tx.approval_status,
        'allocations', v_current
      ),
      pg_catalog.jsonb_build_object(
        'transaction_version', v_version,
        'approval_status', v_tx.approval_status,
        'allocations', '[]'::jsonb
      ),
      pg_catalog.jsonb_build_object(
        'reason', v_reason,
        'approval_preserved', v_tx.approval_status <> 'pending',
        'self_involved', v_tx.created_by IS NOT DISTINCT FROM v_actor,
        'actor_scope', CASE WHEN v_privileged THEN 'manager' ELSE 'owner' END,
        'removed_allocations', v_current,
        'affected_item_ids', pg_catalog.to_jsonb(v_ids),
        'items_before', v_items_before,
        'items_after', v_items
      )
    );

    RETURN private.subsidy_purchase_result(
      'unlink_subsidy_purchase', v_tx.id, v_version, v_tx.approval_status,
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
$$;

ALTER FUNCTION public.unlink_subsidy_purchase(uuid, integer, jsonb, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.unlink_subsidy_purchase(uuid, integer, jsonb, text)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.unlink_subsidy_purchase(uuid, integer, jsonb, text)
  TO authenticated;

COMMENT ON FUNCTION public.unlink_subsidy_purchase(uuid, integer, jsonb, text) IS
  'Issue #215: removes every purchase link of one expense so it becomes an ordinary expense again. Applicant: own pending expense and own items; 会計/admin: pending, or approved with a reason (approval kept). Refunded and rejected expenses, 未執行 / 領収書受領済 / filed items are refused.';

-- ---------------------------------------------------------------------------
-- Post-conditions (the linked-ledger flag is intentionally not asserted)
-- ---------------------------------------------------------------------------
DO $assert$
BEGIN
  IF (SELECT pg_catalog.count(*) FROM pg_catalog.pg_proc AS p
      JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'unlink_subsidy_purchase') <> 1 THEN
    RAISE EXCEPTION 'exactly one unlink_subsidy_purchase overload must exist';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_proc AS p
    JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'unlink_subsidy_purchase'
      AND p.prosecdef
      AND p.proowner = 'postgres'::regrole
      AND p.proconfig @> ARRAY['search_path=""']
      AND NOT pg_catalog.has_function_privilege('anon', p.oid, 'EXECUTE')
      AND NOT pg_catalog.has_function_privilege('service_role', p.oid, 'EXECUTE')
      AND pg_catalog.has_function_privilege('authenticated', p.oid, 'EXECUTE')
  ) THEN
    RAISE EXCEPTION 'unlink_subsidy_purchase must be SECURITY DEFINER, search_path-pinned, owned by postgres and callable by authenticated only';
  END IF;
END;
$assert$;

COMMIT;
