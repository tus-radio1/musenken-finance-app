-- Issue #90 PR8 stage 8a: conversion of current-fiscal-year legacy subsidy
-- items to the linked ledger model. Spec: .claude/docs/plans/subsidy-pr8-spec.md
-- sections 4-9 (decisions Q1-Q7 = A).
--
-- Compatible with the currently deployed application (PR7):
--   * Every object below is new: the append-only conversion record, private
--     classifier / contribution / parser / audit helpers, the read-only
--     inventory RPC and the conversion RPC. No existing function body, trigger
--     or table definition changes; no column is added to an existing table.
--   * Executing a conversion requires the linked-ledger feature flag (Q2 = A);
--     the flag is not touched here and is asserted 'false' before and after.
--     Dry-run previews work with the flag off and write nothing.
--   * No business row is changed (asserted: no conversion row and an
--     unchanged subsidy_items ledger_mode distribution). A fix-forward
--     migration written after the production flip must NOT copy these flag
--     or business-state assertions.
--   * 7c N2 (Q6 = A): a COMMENT on private.transaction_has_any_grant_link.
--
-- Locking contract (unchanged from PR4-PR7): the attached transactions first,
-- in id order, then the subsidy items (the converted item and every item
-- already allocated on those transactions) in id order. No transaction lock is
-- taken after an item lock. Conflicts raise 55000, never a class-40 SQLSTATE.

BEGIN;

DO $assert$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.system_config AS sc
    WHERE sc.key = 'subsidy_linked_ledger_enabled' AND sc.value IS DISTINCT FROM 'false'
  ) THEN
    RAISE EXCEPTION 'PR8a must not run with the linked ledger flag enabled';
  END IF;
END;
$assert$;

-- Ledger mode distribution before this migration, compared in the
-- post-condition block (a staging database may already hold linked items).
SELECT pg_catalog.set_config(
  'pr8.ledger_mode_distribution',
  COALESCE((
    SELECT pg_catalog.jsonb_object_agg(d.ledger_mode, d.items)
    FROM (
      SELECT si.ledger_mode, count(*) AS items
      FROM public.subsidy_items AS si
      GROUP BY si.ledger_mode
    ) AS d
  ), '{}'::jsonb)::text,
  true
);

-- ---------------------------------------------------------------------------
-- 5.2 Conversion record (append-only)
-- ---------------------------------------------------------------------------

CREATE TABLE public.subsidy_item_conversions (
  id                    uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  -- Plain identifier without a foreign key (review S1): an applicant may
  -- hard-delete their own converted 受付中 item; the record outlives it.
  subsidy_item_id       uuid NOT NULL
    CONSTRAINT subsidy_item_conversions_subsidy_item_id_key UNIQUE,
  schema_version        smallint NOT NULL DEFAULT 1
    CONSTRAINT subsidy_item_conversions_schema_version_check CHECK (schema_version = 1),
  converted_by          uuid NOT NULL REFERENCES public.profiles(id),
  converted_at          timestamptz NOT NULL DEFAULT now(),
  reason                text NOT NULL
    CONSTRAINT subsidy_item_conversions_reason_check
    CHECK (char_length(btrim(reason)) BETWEEN 1 AND 1000),
  classification        text NOT NULL
    CONSTRAINT subsidy_item_conversions_classification_check
    CHECK (classification IN ('no_money', 'approved_no_purchase',
      'approved_with_candidate', 'unexecuted_with_candidate')),
  item_before           jsonb NOT NULL
    CONSTRAINT subsidy_item_conversions_item_before_check
    CHECK (jsonb_typeof(item_before) = 'object'),
  item_version_after    integer NOT NULL
    CONSTRAINT subsidy_item_conversions_item_version_after_check
    CHECK (item_version_after > 0),
  legacy_virtual        jsonb NOT NULL
    CONSTRAINT subsidy_item_conversions_legacy_virtual_check
    CHECK (jsonb_typeof(legacy_virtual) = 'object'),
  attached_transactions jsonb NOT NULL DEFAULT '[]'::jsonb
    CONSTRAINT subsidy_item_conversions_attached_transactions_check
    CHECK (jsonb_typeof(attached_transactions) = 'array'),
  report_delta          jsonb NOT NULL
    CONSTRAINT subsidy_item_conversions_report_delta_check
    CHECK (jsonb_typeof(report_delta) = 'object'),
  operation_id          uuid NOT NULL
    CONSTRAINT subsidy_item_conversions_operation_id_key UNIQUE
);
ALTER TABLE public.subsidy_item_conversions OWNER TO postgres;
COMMENT ON TABLE public.subsidy_item_conversions IS
  'Immutable record of each legacy_virtual -> linked conversion (PR8). Written only by convert_subsidy_to_linked; paired with its db_rpc audit row by operation_id. subsidy_item_id has no foreign key: the record outlives a hard delete of the item.';
COMMENT ON COLUMN public.subsidy_item_conversions.item_before IS
  'to_jsonb of the locked legacy item row before the conversion.';
COMMENT ON COLUMN public.subsidy_item_conversions.report_delta IS
  'Budget report delta of the conversion: {fiscal_year_id, accounting_group_id, expenses, pending, income, remaining}.';

REVOKE ALL ON TABLE public.subsidy_item_conversions FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.subsidy_item_conversions TO authenticated;
ALTER TABLE public.subsidy_item_conversions ENABLE ROW LEVEL SECURITY;

-- Same visibility as the filing records: 会計 / admin only.
CREATE POLICY subsidy_item_conversions_select ON public.subsidy_item_conversions
  FOR SELECT TO authenticated
  USING ((SELECT public.is_accounting_or_admin()) AND NOT (SELECT public.is_tier7()));
CREATE POLICY visibility_subsidy_item_conversions_select ON public.subsidy_item_conversions
  AS RESTRICTIVE FOR SELECT TO authenticated
  USING ((SELECT auth.uid()) IS NOT NULL AND (SELECT public.is_active_member()));
CREATE POLICY temp_password_gate_subsidy_item_conversions ON public.subsidy_item_conversions
  AS RESTRICTIVE FOR ALL TO authenticated
  USING (NOT (SELECT public.password_change_pending()))
  WITH CHECK (NOT (SELECT public.password_change_pending()));

CREATE FUNCTION private.guard_subsidy_item_conversions_immutable()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  RAISE EXCEPTION 'subsidy_conversion_immutable' USING ERRCODE = '42501';
END;
$$;
ALTER FUNCTION private.guard_subsidy_item_conversions_immutable() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.guard_subsidy_item_conversions_immutable()
  FROM PUBLIC, anon, authenticated, service_role;

-- Every caller, the owner included ("no grant" does not stop the owner).
CREATE TRIGGER subsidy_item_conversions_immutable
  BEFORE UPDATE OR DELETE ON public.subsidy_item_conversions
  FOR EACH ROW EXECUTE FUNCTION private.guard_subsidy_item_conversions_immutable();
CREATE TRIGGER subsidy_item_conversions_no_truncate
  BEFORE TRUNCATE ON public.subsidy_item_conversions
  FOR EACH STATEMENT EXECUTE FUNCTION private.guard_subsidy_item_conversions_immutable();

-- ---------------------------------------------------------------------------
-- 5.3 Private helpers
-- ---------------------------------------------------------------------------

-- §4.1: the virtual rows a live legacy item contributes to get_budget_usage
-- (20261208110000) and synthesizeLedgerRows. One source for the RPC, the
-- inventory and the tests. Reads no table.
CREATE FUNCTION private.subsidy_legacy_virtual_contribution(
  p_status public.subsidy_status,
  p_actual integer,
  p_approved integer
)
RETURNS TABLE (virtual_expense bigint, virtual_income bigint)
LANGUAGE sql
IMMUTABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT
    CASE WHEN p_status IN ('approved'::public.subsidy_status, 'receipt_received'::public.subsidy_status,
                           'receipt_submitted'::public.subsidy_status, 'paid'::public.subsidy_status,
                           'unexecuted'::public.subsidy_status)
           AND COALESCE(p_actual, 0) > 0
      THEN p_actual::bigint ELSE 0::bigint END,
    CASE WHEN p_status IN ('approved'::public.subsidy_status, 'receipt_received'::public.subsidy_status,
                           'receipt_submitted'::public.subsidy_status, 'paid'::public.subsidy_status)
           AND COALESCE(p_approved, 0) > 0
      THEN p_approved::bigint ELSE 0::bigint END;
$$;

-- §4.2: first match wins, in the order of the specification table and of the
-- §4.3 inventory SQL. 領収書提出済 / 受領済 / 却下 / 申請拒否 are classified
-- before legacy FK rows, which block only statuses that can be converted. p_has_purchase is "a candidate exists" for the
-- inventory and "at least one transaction is supplied" for the RPC.
CREATE FUNCTION private.subsidy_conversion_classify(
  p_status public.subsidy_status,
  p_ledger_mode text,
  p_deleted boolean,
  p_filing_locked boolean,
  p_link_count bigint,
  p_filing_count bigint,
  p_fk_count bigint,
  p_approved integer,
  p_actual integer,
  p_has_item_receipt boolean,
  p_has_purchase boolean
)
RETURNS TABLE (class text, reason text)
LANGUAGE sql
IMMUTABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT pg_catalog.split_part(c.value, ':', 1), pg_catalog.split_part(c.value, ':', 2)
  FROM (
    SELECT CASE
      WHEN COALESCE(p_deleted, false) THEN 'not_convertible:soft_deleted'
      WHEN p_ledger_mode = 'linked' THEN 'not_convertible:already_linked'
      WHEN COALESCE(p_filing_locked, false) OR COALESCE(p_link_count, 0) > 0
        OR COALESCE(p_filing_count, 0) > 0
        THEN 'needs_manual_action:inconsistent_legacy_state'
      -- Statuses that stay legacy are classified before the FK check: a
      -- legacy FK row on an executed item is the legacy mechanism working as
      -- designed (get_budget_usage hides it), not a blocker.
      WHEN p_status = 'receipt_submitted'::public.subsidy_status
        THEN 'not_convertible:submitted_stays_legacy'
      WHEN p_status = 'paid'::public.subsidy_status
        THEN 'not_convertible:paid_stays_legacy'
      WHEN p_status IN ('rejected'::public.subsidy_status, 'application_rejected'::public.subsidy_status)
        THEN 'not_convertible:terminal_no_money'
      WHEN COALESCE(p_fk_count, 0) > 0 THEN 'needs_manual_action:legacy_fk_transactions'
      WHEN p_status IN ('pending'::public.subsidy_status, 'accounting_received'::public.subsidy_status,
                        'application_in_progress'::public.subsidy_status)
        THEN 'convertible:no_money'
      WHEN p_status = 'approved'::public.subsidy_status AND COALESCE(p_approved, 0) <= 0
        THEN 'needs_manual_action:approved_amount_missing'
      WHEN p_status = 'approved'::public.subsidy_status AND COALESCE(p_actual, 0) = 0
        AND COALESCE(p_has_item_receipt, false) AND NOT COALESCE(p_has_purchase, false)
        THEN 'needs_manual_action:receipt_without_actual'
      WHEN p_status = 'approved'::public.subsidy_status AND COALESCE(p_actual, 0) = 0
        THEN 'convertible:approved_no_purchase'
      WHEN p_status = 'approved'::public.subsidy_status AND COALESCE(p_has_purchase, false)
        THEN 'convertible:approved_with_candidate'
      WHEN p_status = 'approved'::public.subsidy_status
        THEN 'needs_manual_action:purchase_not_filed'
      WHEN p_status = 'receipt_received'::public.subsidy_status
        THEN 'needs_manual_action:move_back_to_approved'
      WHEN p_status = 'unexecuted'::public.subsidy_status AND COALESCE(p_has_purchase, false)
        THEN 'convertible:unexecuted_with_candidate'
      WHEN p_status = 'unexecuted'::public.subsidy_status AND COALESCE(p_actual, 0) > 0
        THEN 'needs_manual_action:reimbursement_not_filed'
      WHEN p_status = 'unexecuted'::public.subsidy_status
        THEN 'not_convertible:unexecuted_no_purchase'
      ELSE 'needs_manual_action:unknown_status'
    END AS value
  ) AS c;
$$;

-- p_verified_transactions: 0..20 strict entries with unique transaction ids,
-- returned in transaction-id order. Link fields follow the PR5 allocation
-- parser (private.subsidy_purchase_parse_allocations) exactly.
CREATE FUNCTION private.subsidy_conversion_parse_transactions(p_input jsonb)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_element jsonb;
  v_key text;
  v_quantity numeric;
  v_rows jsonb := '[]'::jsonb;
BEGIN
  IF p_input IS NULL OR pg_catalog.jsonb_typeof(p_input) IS DISTINCT FROM 'array'
    OR pg_catalog.jsonb_array_length(p_input) > 20
  THEN
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END IF;

  FOR v_element IN SELECT elements.value FROM pg_catalog.jsonb_array_elements(p_input) AS elements(value)
  LOOP
    IF pg_catalog.jsonb_typeof(v_element) IS DISTINCT FROM 'object'
      OR NOT (v_element ?& ARRAY['transaction_id', 'expected_version', 'allocated_amount'])
    THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
    FOR v_key IN SELECT keys.key FROM pg_catalog.jsonb_object_keys(v_element) AS keys(key)
    LOOP
      IF NOT (v_key = ANY (ARRAY['transaction_id', 'expected_version', 'allocated_amount',
                                 'actual_quantity', 'actual_unit_price', 'purchase_note'])) THEN
        RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
      END IF;
    END LOOP;

    IF NOT private.subsidy_purchase_is_uuid(v_element -> 'transaction_id')
      OR NOT private.subsidy_purchase_is_yen(v_element -> 'expected_version', false)
      OR NOT private.subsidy_purchase_is_yen(v_element -> 'allocated_amount', false)
    THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;

    v_quantity := NULL;
    IF pg_catalog.jsonb_typeof(v_element -> 'actual_quantity') IS NOT NULL
      AND pg_catalog.jsonb_typeof(v_element -> 'actual_quantity') <> 'null'
    THEN
      IF pg_catalog.jsonb_typeof(v_element -> 'actual_quantity') <> 'number' THEN
        RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
      END IF;
      v_quantity := (v_element ->> 'actual_quantity')::numeric;
      IF v_quantity <= 0 OR v_quantity >= 1000000000
        OR v_quantity <> pg_catalog.round(v_quantity, 3)
      THEN
        RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
      END IF;
      v_quantity := pg_catalog.round(v_quantity, 3);
    END IF;

    IF pg_catalog.jsonb_typeof(v_element -> 'actual_unit_price') IS NOT NULL
      AND pg_catalog.jsonb_typeof(v_element -> 'actual_unit_price') <> 'null'
      AND NOT private.subsidy_purchase_is_yen(v_element -> 'actual_unit_price', true)
    THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;

    IF pg_catalog.jsonb_typeof(v_element -> 'purchase_note') IS NOT NULL
      AND pg_catalog.jsonb_typeof(v_element -> 'purchase_note') <> 'null'
      AND (pg_catalog.jsonb_typeof(v_element -> 'purchase_note') <> 'string'
           OR pg_catalog.char_length(v_element ->> 'purchase_note') > 500)
    THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;

    v_rows := v_rows || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
      'transaction_id', (v_element ->> 'transaction_id')::uuid,
      'expected_version', (v_element ->> 'expected_version')::integer,
      'allocated_amount', (v_element ->> 'allocated_amount')::integer,
      'actual_quantity', v_quantity,
      'actual_unit_price', (v_element ->> 'actual_unit_price')::integer,
      'purchase_note', v_element ->> 'purchase_note'
    ));
  END LOOP;

  IF (SELECT count(DISTINCT rows.value ->> 'transaction_id')
      FROM pg_catalog.jsonb_array_elements(v_rows) AS rows(value))
    <> pg_catalog.jsonb_array_length(v_rows)
  THEN
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END IF;

  RETURN COALESCE((
    SELECT pg_catalog.jsonb_agg(rows.value ORDER BY (rows.value ->> 'transaction_id')::uuid)
    FROM pg_catalog.jsonb_array_elements(v_rows) AS rows(value)
  ), '[]'::jsonb);
END;
$$;

-- A signed whole number of yen within int4.
CREATE FUNCTION private.subsidy_conversion_is_signed_yen(p_value jsonb)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT COALESCE(
    pg_catalog.jsonb_typeof(p_value) = 'number'
      AND (p_value #>> '{}') ~ '^-?(0|[1-9][0-9]{0,9})$'
      AND (p_value #>> '{}')::numeric BETWEEN -2147483648 AND 2147483647,
    false);
$$;

-- p_expected_report_delta: exactly {fiscal_year_id, accounting_group_id,
-- expenses, pending, income}. NULL only in dry-run (returns NULL).
CREATE FUNCTION private.subsidy_conversion_parse_report_delta(p_input jsonb, p_dry_run boolean)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  IF p_input IS NULL OR pg_catalog.jsonb_typeof(p_input) = 'null' THEN
    IF p_dry_run THEN
      RETURN NULL;
    END IF;
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END IF;
  IF pg_catalog.jsonb_typeof(p_input) IS DISTINCT FROM 'object'
    OR (SELECT pg_catalog.array_agg(keys.key ORDER BY keys.key)
        FROM pg_catalog.jsonb_object_keys(p_input) AS keys(key))
       IS DISTINCT FROM ARRAY['accounting_group_id', 'expenses', 'fiscal_year_id', 'income', 'pending']
    OR NOT private.subsidy_purchase_is_yen(p_input -> 'fiscal_year_id', false)
    OR NOT private.subsidy_purchase_is_uuid(p_input -> 'accounting_group_id')
    OR NOT private.subsidy_conversion_is_signed_yen(p_input -> 'expenses')
    OR NOT private.subsidy_conversion_is_signed_yen(p_input -> 'pending')
    OR NOT private.subsidy_conversion_is_signed_yen(p_input -> 'income')
  THEN
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END IF;
  RETURN pg_catalog.jsonb_build_object(
    'fiscal_year_id', (p_input ->> 'fiscal_year_id')::integer,
    'accounting_group_id', (p_input ->> 'accounting_group_id')::uuid,
    'expenses', (p_input ->> 'expenses')::bigint,
    'pending', (p_input ->> 'pending')::bigint,
    'income', (p_input ->> 'income')::bigint
  );
END;
$$;

-- Every link (any role) of the given transactions in canonical order; used
-- to detect a change between the unlocked read and the item locks.
CREATE FUNCTION private.subsidy_conversion_tx_links(p_transaction_ids uuid[])
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
      'transaction_id', l.transaction_id,
      'subsidy_item_id', l.subsidy_item_id,
      'role', l.role,
      'allocated_amount', l.allocated_amount
    ) ORDER BY l.transaction_id, l.subsidy_item_id), '[]'::jsonb)
  FROM public.subsidy_item_links AS l
  WHERE l.transaction_id = ANY (p_transaction_ids);
$$;

-- One semantic db_rpc row per conversion (§7.10). Its failure aborts the RPC.
CREATE FUNCTION private.subsidy_conversion_audit(
  p_operation_id uuid,
  p_item_id uuid,
  p_actor uuid,
  p_old jsonb,
  p_new jsonb,
  p_metadata jsonb
)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  INSERT INTO public.audit_logs (
    table_name, record_id, action, old_data, new_data, changed_by,
    source, actor_kind, operation_id
  ) VALUES (
    'subsidy_items', p_item_id::text, 'UPDATE', p_old,
    COALESCE(p_new, '{}'::jsonb) || pg_catalog.jsonb_build_object(
      '_rpc', pg_catalog.jsonb_build_object('name', 'convert_subsidy_to_linked')
        || COALESCE(p_metadata, '{}'::jsonb)
    ),
    p_actor, 'db_rpc', 'user', p_operation_id
  );
END;
$$;

ALTER FUNCTION private.subsidy_legacy_virtual_contribution(public.subsidy_status, integer, integer) OWNER TO postgres;
ALTER FUNCTION private.subsidy_conversion_classify(public.subsidy_status, text, boolean, boolean, bigint, bigint, bigint, integer, integer, boolean, boolean) OWNER TO postgres;
ALTER FUNCTION private.subsidy_conversion_parse_transactions(jsonb) OWNER TO postgres;
ALTER FUNCTION private.subsidy_conversion_is_signed_yen(jsonb) OWNER TO postgres;
ALTER FUNCTION private.subsidy_conversion_parse_report_delta(jsonb, boolean) OWNER TO postgres;
ALTER FUNCTION private.subsidy_conversion_tx_links(uuid[]) OWNER TO postgres;
ALTER FUNCTION private.subsidy_conversion_audit(uuid, uuid, uuid, jsonb, jsonb, jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION
  private.subsidy_legacy_virtual_contribution(public.subsidy_status, integer, integer),
  private.subsidy_conversion_classify(public.subsidy_status, text, boolean, boolean, bigint, bigint, bigint, integer, integer, boolean, boolean),
  private.subsidy_conversion_parse_transactions(jsonb),
  private.subsidy_conversion_is_signed_yen(jsonb),
  private.subsidy_conversion_parse_report_delta(jsonb, boolean),
  private.subsidy_conversion_tx_links(uuid[]),
  private.subsidy_conversion_audit(uuid, uuid, uuid, jsonb, jsonb, jsonb)
  FROM PUBLIC, anon, authenticated, service_role;
-- The two table-free IMMUTABLE helpers are called by the SECURITY INVOKER
-- inventory RPC as the caller. The private schema is not exposed through the
-- Data API (USAGE was granted by 20261206140000).
GRANT EXECUTE ON FUNCTION
  private.subsidy_legacy_virtual_contribution(public.subsidy_status, integer, integer),
  private.subsidy_conversion_classify(public.subsidy_status, text, boolean, boolean, bigint, bigint, bigint, integer, integer, boolean, boolean)
  TO authenticated;

-- ---------------------------------------------------------------------------
-- 6. Inventory RPC (read-only, SECURITY INVOKER: every read goes through the
--    caller's RLS; soft-deleted items are visible to admin only)
-- ---------------------------------------------------------------------------

CREATE FUNCTION public.get_subsidy_conversion_inventory()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_fy integer;
  v_items jsonb;
  v_summary jsonb;
BEGIN
  IF auth.uid() IS NULL OR auth.role() IS DISTINCT FROM 'authenticated'
    OR public.password_change_pending() OR public.is_tier7()
    OR NOT public.is_accounting_or_admin()
  THEN
    RAISE EXCEPTION 'subsidy_conversion_permission_denied' USING ERRCODE = '42501';
  END IF;

  SELECT fy.year INTO v_fy
  FROM public.fiscal_years AS fy
  WHERE fy.is_current IS TRUE;

  WITH candidates AS (
    -- §4.1 candidate 経費申請 of live legacy items, as far as the caller can
    -- read them. Same predicate as the §4.3 inventory SQL.
    SELECT si.id AS item_id, t.id AS transaction_id, t.version, t.date,
      pg_catalog.abs(t.amount::bigint) AS amount, t.approval_status, t.description,
      t.created_by,
      pg_catalog.abs(t.amount::bigint) - COALESCE(pa.total, 0) AS unallocated_amount,
      (COALESCE(si.actual_amount, 0) > 0
        AND pg_catalog.abs(t.amount::bigint) = si.actual_amount) AS exact_amount_match,
      COALESCE(pg_catalog.char_length(pg_catalog.btrim(si.name)) > 0
        AND pg_catalog.strpos(t.description, pg_catalog.btrim(si.name)) > 0, false) AS name_match
    FROM public.subsidy_items AS si
    JOIN public.transactions AS t ON t.accounting_group_id = si.accounting_group_id
    LEFT JOIN LATERAL (
      SELECT sum(pl.allocated_amount)::bigint AS total
      FROM public.subsidy_item_links AS pl
      WHERE pl.transaction_id = t.id AND pl.role = 'purchase'
    ) AS pa ON true
    WHERE si.fiscal_year_id = v_fy
      AND si.deleted_at IS NULL
      AND si.ledger_mode = 'legacy_virtual'
      AND t.deleted_at IS NULL
      AND t.transaction_kind = 'expense'
      AND t.amount < 0
      AND t.transfer_id IS NULL
      AND t.subsidy_item_id IS NULL
      AND NULLIF(pg_catalog.btrim(COALESCE(t.receipt_url, '')), '') IS NOT NULL
      AND (
        t.approval_status IN ('pending', 'approved', 'refunded')
        OR (t.approval_status IN ('accepted', 'receipt_received')
            AND t.approved_by IS NOT NULL AND t.approved_at IS NOT NULL)
      )
      AND NOT EXISTS (
        SELECT 1 FROM public.subsidy_item_links AS gl
        WHERE gl.transaction_id = t.id AND gl.role = 'grant'
      )
      AND NOT (
        t.approval_status = 'refunded'
        AND EXISTS (SELECT 1 FROM public.subsidy_item_links AS rl WHERE rl.transaction_id = t.id)
      )
      AND pg_catalog.abs(t.amount::bigint) > COALESCE(pa.total, 0)
      AND (
        (COALESCE(si.actual_amount, 0) > 0
          AND pg_catalog.abs(t.amount::bigint) = si.actual_amount)
        OR (pg_catalog.char_length(pg_catalog.btrim(si.name)) > 0
          AND pg_catalog.strpos(t.description, pg_catalog.btrim(si.name)) > 0)
      )
  ), ranked AS (
    SELECT c.*, row_number() OVER (
      PARTITION BY c.item_id
      ORDER BY c.exact_amount_match DESC, c.name_match DESC, c.date DESC, c.transaction_id
    ) AS rank_no
    FROM candidates AS c
  ), item_facts AS (
    SELECT si.id, si.name, si.status, si.version, si.ledger_mode, si.deleted_at,
      si.filing_locked, si.accounting_group_id, si.applicant_id,
      si.requested_amount, si.approved_amount, COALESCE(si.actual_amount, 0) AS actual_amount,
      NULLIF(pg_catalog.btrim(COALESCE(si.receipt_url, '')), '') IS NOT NULL AS has_item_receipt,
      (SELECT count(*) FROM public.transactions AS t WHERE t.subsidy_item_id = si.id) AS fk_count,
      (SELECT count(*) FROM public.subsidy_item_links AS l WHERE l.subsidy_item_id = si.id) AS link_count,
      (SELECT count(*) FROM public.subsidy_item_filings AS f WHERE f.subsidy_item_id = si.id) AS filing_count,
      (SELECT count(*) FROM candidates AS c WHERE c.item_id = si.id) AS candidate_count
    FROM public.subsidy_items AS si
    WHERE si.fiscal_year_id = v_fy
  ), classified AS (
    SELECT f.*, cls.class, cls.reason,
      (f.ledger_mode = 'legacy_virtual' AND f.deleted_at IS NULL
        AND f.status IN ('receipt_submitted', 'paid')
        AND f.candidate_count > 0) AS possible_double_count,
      -- Deltas only for statuses PR8 can convert (review N8, §4.3).
      CASE WHEN f.ledger_mode = 'legacy_virtual' AND f.deleted_at IS NULL
          AND f.status IN ('approved', 'receipt_received', 'unexecuted')
        THEN contribution.virtual_expense ELSE 0 END AS virtual_expense,
      CASE WHEN f.ledger_mode = 'legacy_virtual' AND f.deleted_at IS NULL
          AND f.status IN ('approved', 'receipt_received', 'unexecuted')
        THEN contribution.virtual_income ELSE 0 END AS virtual_income
    FROM item_facts AS f
    CROSS JOIN LATERAL private.subsidy_conversion_classify(
      f.status, f.ledger_mode, f.deleted_at IS NOT NULL, f.filing_locked,
      f.link_count, f.filing_count, f.fk_count, f.approved_amount, f.actual_amount,
      f.has_item_receipt, f.candidate_count > 0
    ) AS cls
    CROSS JOIN LATERAL private.subsidy_legacy_virtual_contribution(
      f.status, f.actual_amount, f.approved_amount
    ) AS contribution
  )
  SELECT
    (SELECT pg_catalog.jsonb_agg(
        CASE WHEN c.deleted_at IS NOT NULL THEN
          pg_catalog.jsonb_build_object('id', c.id, 'deleted', true,
            'class', c.class, 'reason', c.reason)
        ELSE
          pg_catalog.jsonb_build_object(
            'id', c.id, 'name', c.name, 'status', c.status, 'version', c.version,
            'accounting_group_id', c.accounting_group_id, 'applicant_id', c.applicant_id,
            'requested_amount', c.requested_amount, 'approved_amount', c.approved_amount,
            'actual_amount', c.actual_amount, 'has_item_receipt', c.has_item_receipt,
            'deleted', false, 'class', c.class, 'reason', c.reason,
            'possible_double_count', c.possible_double_count,
            'report_delta', pg_catalog.jsonb_build_object(
              'expenses', -c.virtual_expense, 'pending', 0,
              'income', -c.virtual_income,
              'remaining', c.virtual_expense - c.virtual_income),
            'candidates', COALESCE((
              SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
                  'transaction_id', r.transaction_id, 'version', r.version, 'date', r.date,
                  'amount', r.amount, 'approval_status', r.approval_status,
                  'description', r.description, 'created_by', r.created_by,
                  'receipt_present', true, 'unallocated_amount', r.unallocated_amount,
                  'exact_amount_match', r.exact_amount_match, 'name_match', r.name_match
                ) ORDER BY r.rank_no)
              FROM ranked AS r
              WHERE r.item_id = c.id AND r.rank_no <= 20
            ), '[]'::jsonb))
        END
        ORDER BY c.class, c.reason, c.name, c.id)
     FROM classified AS c),
    (SELECT pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
        'class', s.class, 'reason', s.reason, 'items', s.items) ORDER BY s.class, s.reason)
     FROM (SELECT c.class, c.reason, count(*) AS items FROM classified AS c
           GROUP BY c.class, c.reason) AS s)
  INTO v_items, v_summary;

  RETURN pg_catalog.jsonb_build_object(
    'schema_version', 1,
    'fiscal_year_id', v_fy,
    'flag_enabled', private.subsidy_linked_ledger_enabled(),
    'summary', COALESCE(v_summary, '[]'::jsonb),
    'items', COALESCE(v_items, '[]'::jsonb)
  );
END;
$$;

ALTER FUNCTION public.get_subsidy_conversion_inventory() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_subsidy_conversion_inventory() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_subsidy_conversion_inventory() TO authenticated;
COMMENT ON FUNCTION public.get_subsidy_conversion_inventory() IS
  'PR8 read-only inventory of current-fiscal-year subsidy items for the legacy -> linked conversion. SECURITY INVOKER: advisory only, convert_subsidy_to_linked (dry-run) is authoritative.';

-- ---------------------------------------------------------------------------
-- 7. convert_subsidy_to_linked
-- ---------------------------------------------------------------------------

CREATE FUNCTION public.convert_subsidy_to_linked(
  p_id uuid,
  p_expected_status public.subsidy_status,
  p_expected_version integer,
  p_verified_transactions jsonb,
  p_expected_report_delta jsonb,
  p_reason text,
  p_dry_run boolean DEFAULT false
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
  v_flag boolean;
  v_entries jsonb;
  v_expected_delta jsonb;
  v_reason text;
  v_tx_ids uuid[];
  v_attach_count integer;
  v_links_before jsonb;
  v_union uuid[];
  v_item public.subsidy_items%ROWTYPE;
  v_item_after public.subsidy_items%ROWTYPE;
  v_tx public.transactions%ROWTYPE;
  v_entry jsonb;
  v_link_count bigint;
  v_filing_count bigint;
  v_fk_count bigint;
  v_has_item_receipt boolean;
  v_current_year boolean;
  v_class text;
  v_reason_code text;
  v_virtual_expense bigint := 0;
  v_virtual_income bigint := 0;
  v_delta jsonb;
  v_item_blocker text;
  v_tx_blocker text;
  v_existing bigint;
  v_blockers jsonb := '[]'::jsonb;
  v_warnings jsonb := '[]'::jsonb;
  v_transactions jsonb := '[]'::jsonb;
  v_attached jsonb := '[]'::jsonb;
  v_alloc_total bigint := 0;
  v_any_confirmed boolean := false;
  v_any_refunded boolean := false;
  v_self_involved boolean;
  v_version_after integer;
  v_operation_id uuid;
  v_conversion_id uuid;
  v_error text;
  v_legacy_virtual jsonb;
  v_classification jsonb;
BEGIN
  BEGIN
    -- 7.3 (1)-(3): actor, role and flag, before any input is trusted.
    SELECT actor.actor_id, actor.is_admin, actor.is_accounting
    INTO v_actor, v_is_admin, v_is_accounting
    FROM private.subsidy_purchase_actor() AS actor;
    IF NOT (v_is_admin OR v_is_accounting) THEN
      RAISE EXCEPTION 'subsidy_conversion_permission_denied' USING ERRCODE = '42501';
    END IF;
    IF p_dry_run IS NULL THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
    v_flag := private.subsidy_linked_ledger_enabled();
    IF NOT p_dry_run AND NOT v_flag THEN
      RAISE EXCEPTION 'subsidy_linked_feature_disabled' USING ERRCODE = '42501';
    END IF;

    -- 7.2: the whole input grammar, before any lock (dry-run included).
    IF p_id IS NULL OR p_expected_status IS NULL OR p_expected_version IS NULL
      OR p_expected_version <= 0
    THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
    v_entries := private.subsidy_conversion_parse_transactions(p_verified_transactions);
    v_expected_delta := private.subsidy_conversion_parse_report_delta(p_expected_report_delta, p_dry_run);
    v_reason := private.subsidy_purchase_parse_reason(p_reason);
    v_tx_ids := ARRAY(
      SELECT (e.value ->> 'transaction_id')::uuid
      FROM pg_catalog.jsonb_array_elements(v_entries) AS e(value)
      ORDER BY 1
    );
    v_attach_count := pg_catalog.cardinality(v_tx_ids);

    -- 7.4: transactions by id, then the item union by id. Nothing is locked
    -- after the items.
    PERFORM 1 FROM public.transactions AS t
    WHERE t.id = ANY (v_tx_ids)
    ORDER BY t.id
    FOR UPDATE;
    v_links_before := private.subsidy_conversion_tx_links(v_tx_ids);
    v_union := ARRAY(
      SELECT DISTINCT ids.id
      FROM pg_catalog.unnest(ARRAY[p_id] || ARRAY(
        SELECT (l.value ->> 'subsidy_item_id')::uuid
        FROM pg_catalog.jsonb_array_elements(v_links_before) AS l(value)
      )) AS ids(id)
      ORDER BY ids.id
    );
    PERFORM 1 FROM public.subsidy_items AS si
    WHERE si.id = ANY (v_union)
    ORDER BY si.id
    FOR UPDATE;
    IF private.subsidy_conversion_tx_links(v_tx_ids) IS DISTINCT FROM v_links_before THEN
      RAISE EXCEPTION 'subsidy_conversion_conflict' USING ERRCODE = '55000';
    END IF;

    -- 7.3 (4)-(5) and 7.4 (6) on the locked item.
    SELECT si.* INTO v_item FROM public.subsidy_items AS si WHERE si.id = p_id;
    IF NOT FOUND OR v_item.deleted_at IS NOT NULL
      OR NOT private.subsidy_purchase_items_visible(ARRAY[p_id], v_actor, v_is_admin)
    THEN
      RAISE EXCEPTION 'subsidy_item_not_found' USING ERRCODE = 'P0002';
    END IF;
    IF NOT public.can_file_into_group(v_item.accounting_group_id) THEN
      RAISE EXCEPTION 'subsidy_group_filing_denied' USING ERRCODE = '42501';
    END IF;
    IF v_item.status IS DISTINCT FROM p_expected_status
      OR v_item.version IS DISTINCT FROM p_expected_version
    THEN
      RAISE EXCEPTION 'subsidy_conversion_conflict' USING ERRCODE = '55000';
    END IF;

    -- 7.3 (5) and 7.4 (6) on the locked transactions.
    FOR v_entry IN SELECT e.value FROM pg_catalog.jsonb_array_elements(v_entries) AS e(value)
    LOOP
      SELECT t.* INTO v_tx FROM public.transactions AS t
      WHERE t.id = (v_entry ->> 'transaction_id')::uuid;
      IF NOT FOUND OR NOT private.subsidy_purchase_tx_visible(
        v_tx.created_by, v_tx.accounting_group_id, v_tx.deleted_at, v_actor, v_is_admin)
      THEN
        RAISE EXCEPTION 'subsidy_purchase_not_found' USING ERRCODE = 'P0002';
      END IF;
      IF v_tx.version IS DISTINCT FROM (v_entry ->> 'expected_version')::integer THEN
        RAISE EXCEPTION 'subsidy_conversion_conflict' USING ERRCODE = '55000';
      END IF;
    END LOOP;

    -- Item facts. Links, filings and legacy FK rows are read after the item
    -- lock: no RPC adds them to a locked legacy item.
    SELECT count(*) INTO v_link_count FROM public.subsidy_item_links AS l WHERE l.subsidy_item_id = p_id;
    SELECT count(*) INTO v_filing_count FROM public.subsidy_item_filings AS f WHERE f.subsidy_item_id = p_id;
    SELECT count(*) INTO v_fk_count FROM public.transactions AS t WHERE t.subsidy_item_id = p_id;
    v_has_item_receipt := NULLIF(pg_catalog.btrim(COALESCE(v_item.receipt_url, '')), '') IS NOT NULL;
    v_current_year := private.subsidy_purchase_year_is_current(v_item.fiscal_year_id);

    SELECT c.class, c.reason INTO v_class, v_reason_code
    FROM private.subsidy_conversion_classify(
      v_item.status, v_item.ledger_mode, false, v_item.filing_locked,
      v_link_count, v_filing_count, v_fk_count, v_item.approved_amount,
      v_item.actual_amount, v_has_item_receipt, v_attach_count > 0
    ) AS c;

    -- 7.6: the report delta is the removal of the item's virtual rows. A
    -- linked item has none.
    IF v_item.ledger_mode = 'legacy_virtual' THEN
      SELECT c.virtual_expense, c.virtual_income INTO v_virtual_expense, v_virtual_income
      FROM private.subsidy_legacy_virtual_contribution(
        v_item.status, v_item.actual_amount, v_item.approved_amount) AS c;
    END IF;
    v_legacy_virtual := pg_catalog.jsonb_build_object(
      'virtual_expense', v_virtual_expense, 'virtual_income', v_virtual_income);
    v_delta := pg_catalog.jsonb_build_object(
      'fiscal_year_id', v_item.fiscal_year_id,
      'accounting_group_id', v_item.accounting_group_id,
      'expenses', -v_virtual_expense,
      'pending', 0,
      'income', -v_virtual_income,
      'remaining', v_virtual_expense - v_virtual_income
    );

    -- 7.5 item blockers, in precedence order: already linked, fiscal year,
    -- then the classification (inconsistent state, FK rows, status rules).
    IF v_item.ledger_mode = 'linked' THEN
      v_blockers := v_blockers || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
        'code', 'subsidy_conversion_already_linked', 'field', NULL, 'transaction_id', NULL));
    END IF;
    IF NOT v_current_year THEN
      v_blockers := v_blockers || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
        'code', 'subsidy_conversion_not_current_year', 'field', NULL, 'transaction_id', NULL));
    END IF;
    v_item_blocker := CASE v_reason_code
      WHEN 'inconsistent_legacy_state' THEN 'subsidy_conversion_inconsistent_state'
      WHEN 'legacy_fk_transactions' THEN 'subsidy_conversion_legacy_fk_present'
      WHEN 'no_money' THEN
        CASE WHEN v_attach_count > 0 THEN 'subsidy_conversion_purchase_not_allowed' END
      WHEN 'approved_amount_missing' THEN 'subsidy_conversion_approved_amount_required'
      WHEN 'receipt_without_actual' THEN 'subsidy_conversion_purchase_required'
      WHEN 'purchase_not_filed' THEN 'subsidy_conversion_purchase_required'
      WHEN 'reimbursement_not_filed' THEN 'subsidy_conversion_purchase_required'
      WHEN 'unexecuted_no_purchase' THEN 'subsidy_conversion_purchase_required'
      WHEN 'move_back_to_approved' THEN 'subsidy_conversion_move_back_required'
      WHEN 'submitted_stays_legacy' THEN 'subsidy_conversion_status_not_convertible'
      WHEN 'paid_stays_legacy' THEN 'subsidy_conversion_status_not_convertible'
      WHEN 'terminal_no_money' THEN 'subsidy_conversion_status_not_convertible'
      WHEN 'unknown_status' THEN 'subsidy_conversion_status_not_convertible'
      ELSE NULL
    END;
    IF v_item_blocker IS NOT NULL THEN
      v_blockers := v_blockers || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
        'code', v_item_blocker,
        'field', CASE WHEN v_item_blocker IN ('subsidy_conversion_purchase_required',
                   'subsidy_conversion_purchase_not_allowed') THEN 'verified_transactions' END,
        'transaction_id', NULL));
    END IF;

    -- 7.5 transaction rules (link_existing_subsidy_purchase rules except the
    -- item status rule), first failing rule per transaction, id order.
    FOR v_entry IN SELECT e.value FROM pg_catalog.jsonb_array_elements(v_entries) AS e(value)
    LOOP
      SELECT t.* INTO v_tx FROM public.transactions AS t
      WHERE t.id = (v_entry ->> 'transaction_id')::uuid;
      SELECT COALESCE(sum(l.allocated_amount::bigint), 0) INTO v_existing
      FROM public.subsidy_item_links AS l
      WHERE l.transaction_id = v_tx.id AND l.role = 'purchase';

      v_tx_blocker := CASE
        WHEN v_tx.transaction_kind IS DISTINCT FROM 'expense' OR v_tx.amount >= 0
          OR v_tx.transfer_id IS NOT NULL OR v_tx.subsidy_item_id IS NOT NULL
          OR EXISTS (SELECT 1 FROM public.subsidy_item_links AS gl
                     WHERE gl.transaction_id = v_tx.id AND gl.role = 'grant')
          THEN 'subsidy_purchase_state_invalid'
        WHEN NOT (v_tx.approval_status = 'pending'
          OR private.subsidy_purchase_is_confirmed(v_tx.approval_status, v_tx.approved_by, v_tx.approved_at))
          THEN 'subsidy_purchase_state_invalid'
        WHEN NULLIF(pg_catalog.btrim(COALESCE(v_tx.receipt_url, '')), '') IS NULL
          THEN 'subsidy_receipt_required'
        WHEN v_tx.accounting_group_id IS DISTINCT FROM v_item.accounting_group_id
          THEN 'subsidy_invalid_input'
        WHEN v_tx.approval_status = 'refunded'
          AND EXISTS (SELECT 1 FROM public.subsidy_item_links AS pl
                      WHERE pl.transaction_id = v_tx.id AND pl.role = 'purchase')
          THEN 'subsidy_transition_consult_required'
        WHEN v_existing + (v_entry ->> 'allocated_amount')::bigint > pg_catalog.abs(v_tx.amount::bigint)
          THEN 'subsidy_purchase_allocation_exceeded'
        WHEN EXISTS (
          SELECT 1 FROM public.subsidy_item_links AS sl
          JOIN public.subsidy_items AS sib ON sib.id = sl.subsidy_item_id
          WHERE sl.transaction_id = v_tx.id AND sl.subsidy_item_id <> p_id
            AND private.subsidy_purchase_item_frozen(sib.id, sib.status, sib.filing_locked))
          THEN 'subsidy_purchase_locked'
        WHEN EXISTS (
          SELECT 1 FROM public.subsidy_item_links AS sl
          JOIN public.subsidy_items AS sib ON sib.id = sl.subsidy_item_id
          WHERE sl.transaction_id = v_tx.id AND sl.subsidy_item_id <> p_id
            AND sib.status = 'receipt_received')
          THEN 'subsidy_transition_consult_required'
        WHEN v_tx.fiscal_year_id IS NULL
          OR NOT EXISTS (SELECT 1 FROM public.fiscal_years AS fy WHERE fy.year = v_tx.fiscal_year_id)
          THEN 'subsidy_purchase_fiscal_year_invalid'
        WHEN NOT v_is_admin AND NOT private.subsidy_purchase_year_is_current(v_tx.fiscal_year_id)
          THEN 'subsidy_past_year_denied'
        ELSE NULL
      END;
      IF v_tx_blocker IS NOT NULL THEN
        v_blockers := v_blockers || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
          'code', v_tx_blocker, 'field', 'verified_transactions', 'transaction_id', v_tx.id));
      END IF;

      v_alloc_total := v_alloc_total + (v_entry ->> 'allocated_amount')::bigint;
      v_any_confirmed := v_any_confirmed OR v_tx.approval_status IN ('approved', 'refunded');
      v_any_refunded := v_any_refunded OR v_tx.approval_status = 'refunded';
      v_transactions := v_transactions || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
        'transaction_id', v_tx.id,
        'version', v_tx.version,
        'version_after', NULL,
        'approval_status', v_tx.approval_status,
        'amount', pg_catalog.abs(v_tx.amount::bigint),
        'existing_allocated_total', v_existing,
        'allocated_amount', (v_entry ->> 'allocated_amount')::integer
      ));
    END LOOP;

    IF v_reason IS NULL THEN
      v_blockers := v_blockers || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
        'code', 'subsidy_reason_required', 'field', 'reason', 'transaction_id', NULL));
    END IF;
    -- Q2 = A: the preview stays available while the flag is off.
    IF NOT v_flag THEN
      v_blockers := v_blockers || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
        'code', 'subsidy_linked_feature_disabled', 'field', NULL, 'transaction_id', NULL));
    END IF;

    -- 7.9 warnings (closed enum, fixed order).
    SELECT v_item.applicant_id = v_actor OR EXISTS (
      SELECT 1 FROM public.transactions AS t
      WHERE t.id = ANY (v_tx_ids) AND t.created_by = v_actor
    ) INTO v_self_involved;
    IF v_virtual_income > 0 THEN
      v_warnings := v_warnings || '["conversion_removes_virtual_income"]'::jsonb;
    END IF;
    IF v_virtual_expense > 0 THEN
      v_warnings := v_warnings || '["conversion_removes_virtual_expense"]'::jsonb;
    END IF;
    IF v_virtual_expense > 0 AND v_attach_count > 0 THEN
      v_warnings := v_warnings || '["conversion_resolves_double_count"]'::jsonb;
    END IF;
    IF COALESCE(v_item.actual_amount, 0) > 0 AND v_attach_count > 0
      AND v_alloc_total <> v_item.actual_amount::bigint
    THEN
      v_warnings := v_warnings || '["conversion_purchase_differs_from_actual"]'::jsonb;
    END IF;
    IF v_any_confirmed THEN
      v_warnings := v_warnings || '["conversion_attaches_confirmed_purchase"]'::jsonb;
    END IF;
    IF v_any_refunded THEN
      v_warnings := v_warnings || '["conversion_attaches_refunded_purchase"]'::jsonb;
    END IF;
    IF v_has_item_receipt THEN
      v_warnings := v_warnings || '["conversion_legacy_receipt_retained"]'::jsonb;
    END IF;
    IF v_self_involved THEN
      v_warnings := v_warnings || '["conversion_self_involved"]'::jsonb;
    END IF;
    v_warnings := v_warnings || '["conversion_irreversible"]'::jsonb;

    v_classification := pg_catalog.jsonb_build_object('class', v_class, 'reason', v_reason_code);

    IF p_dry_run THEN
      RETURN pg_catalog.jsonb_build_object(
        'schema_version', 1,
        'operation', 'convert_subsidy_to_linked',
        'dry_run', true, 'applied', false, 'noop', false,
        'operation_id', NULL, 'conversion_id', NULL,
        'classification', v_classification,
        'item', pg_catalog.jsonb_build_object(
          'id', v_item.id, 'status', v_item.status, 'version', v_item.version,
          'ledger_mode', v_item.ledger_mode, 'projected_ledger_mode', 'linked',
          'requested_amount', v_item.requested_amount,
          'approved_amount', v_item.approved_amount,
          'actual_amount', v_item.actual_amount,
          'has_item_receipt', v_has_item_receipt),
        'legacy_virtual', v_legacy_virtual,
        'transactions', v_transactions,
        'report_delta', v_delta,
        'wallet_balances_unchanged', true,
        'warnings', v_warnings,
        'blockers', v_blockers,
        'can_execute', pg_catalog.jsonb_array_length(v_blockers) = 0,
        'reason_required', true,
        'self_involved', v_self_involved
      );
    END IF;

    -- 7.4 (8): the acknowledged delta must still be the computed one.
    IF v_expected_delta IS DISTINCT FROM (v_delta - 'remaining') THEN
      RAISE EXCEPTION 'subsidy_conversion_preview_stale' USING ERRCODE = '55000';
    END IF;
    IF pg_catalog.jsonb_array_length(v_blockers) > 0 THEN
      v_error := v_blockers -> 0 ->> 'code';
      IF v_error IN ('subsidy_conversion_purchase_not_allowed', 'subsidy_purchase_fiscal_year_invalid',
          'subsidy_invalid_input', 'subsidy_reason_required', 'subsidy_receipt_required',
          'subsidy_purchase_state_invalid', 'subsidy_purchase_allocation_exceeded')
      THEN
        RAISE EXCEPTION '%', v_error USING ERRCODE = '22023';
      END IF;
      RAISE EXCEPTION '%', v_error USING ERRCODE = '42501';
    END IF;

    -- 7.7 effects. One item update (one version bump), then the links, then
    -- one revision bump per attached transaction, in id order.
    UPDATE public.subsidy_items AS si
    SET ledger_mode = 'linked',
        purchase_revision = si.purchase_revision + CASE WHEN v_attach_count > 0 THEN 1 ELSE 0 END,
        updated_at = pg_catalog.now()
    WHERE si.id = p_id
    RETURNING si.* INTO v_item_after;

    INSERT INTO public.subsidy_item_links (
      subsidy_item_id, transaction_id, role, allocated_amount, actual_quantity,
      actual_unit_price, purchase_note, created_by
    )
    SELECT p_id, e.transaction_id, 'purchase', e.allocated_amount, e.actual_quantity,
      e.actual_unit_price, e.purchase_note, v_actor
    FROM pg_catalog.jsonb_to_recordset(v_entries) AS e(
      transaction_id uuid, allocated_amount integer, actual_quantity numeric,
      actual_unit_price integer, purchase_note text
    )
    ORDER BY e.transaction_id;

    v_transactions := '[]'::jsonb;
    FOR v_entry IN SELECT e.value FROM pg_catalog.jsonb_array_elements(v_entries) AS e(value)
    LOOP
      SELECT t.* INTO v_tx FROM public.transactions AS t
      WHERE t.id = (v_entry ->> 'transaction_id')::uuid;
      SELECT COALESCE(sum(l.allocated_amount::bigint), 0) INTO v_existing
      FROM public.subsidy_item_links AS l
      WHERE l.transaction_id = v_tx.id AND l.role = 'purchase' AND l.subsidy_item_id <> p_id;
      UPDATE public.transactions AS t
      SET subsidy_purchase_revision = t.subsidy_purchase_revision + 1,
          updated_at = pg_catalog.now()
      WHERE t.id = v_tx.id
      RETURNING t.version INTO v_version_after;
      v_transactions := v_transactions || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
        'transaction_id', v_tx.id,
        'version', v_tx.version,
        'version_after', v_version_after,
        'approval_status', v_tx.approval_status,
        'amount', pg_catalog.abs(v_tx.amount::bigint),
        'existing_allocated_total', v_existing,
        'allocated_amount', (v_entry ->> 'allocated_amount')::integer
      ));
      v_attached := v_attached || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
        'transaction_id', v_tx.id,
        'version_before', v_tx.version,
        'version_after', v_version_after,
        'approval_status', v_tx.approval_status,
        'amount', pg_catalog.abs(v_tx.amount::bigint),
        'existing_allocated_total', v_existing,
        'allocated_amount', (v_entry ->> 'allocated_amount')::integer,
        'actual_quantity', v_entry -> 'actual_quantity',
        'actual_unit_price', v_entry -> 'actual_unit_price',
        'purchase_note', v_entry -> 'purchase_note'
      ));
    END LOOP;

    v_operation_id := pg_catalog.gen_random_uuid();
    v_conversion_id := pg_catalog.gen_random_uuid();
    INSERT INTO public.subsidy_item_conversions (
      id, subsidy_item_id, converted_by, reason, classification, item_before,
      item_version_after, legacy_virtual, attached_transactions, report_delta, operation_id
    ) VALUES (
      v_conversion_id, p_id, v_actor, v_reason, v_reason_code, pg_catalog.to_jsonb(v_item),
      v_item_after.version, v_legacy_virtual, v_attached, v_delta, v_operation_id
    );

    PERFORM private.subsidy_conversion_audit(
      v_operation_id, p_id, v_actor,
      pg_catalog.jsonb_build_object(
        'status', v_item.status, 'version', v_item.version,
        'ledger_mode', v_item.ledger_mode, 'purchase_revision', v_item.purchase_revision),
      pg_catalog.jsonb_build_object(
        'status', v_item_after.status, 'version', v_item_after.version,
        'ledger_mode', v_item_after.ledger_mode, 'purchase_revision', v_item_after.purchase_revision),
      pg_catalog.jsonb_build_object(
        'reason', v_reason,
        'classification', v_classification,
        'item_before', pg_catalog.jsonb_build_object(
          'status', v_item.status, 'version', v_item.version, 'ledger_mode', v_item.ledger_mode,
          'requested_amount', v_item.requested_amount, 'approved_amount', v_item.approved_amount,
          'actual_amount', v_item.actual_amount),
        'item_after', pg_catalog.jsonb_build_object(
          'version', v_item_after.version, 'ledger_mode', v_item_after.ledger_mode,
          'purchase_revision', v_item_after.purchase_revision),
        'legacy_virtual', v_legacy_virtual,
        'report_delta', v_delta,
        'attached', v_attached,
        'warnings', v_warnings,
        'self_involved', v_self_involved,
        'conversion_id', v_conversion_id
      )
    );

    RETURN pg_catalog.jsonb_build_object(
      'schema_version', 1,
      'operation', 'convert_subsidy_to_linked',
      'dry_run', false, 'applied', true, 'noop', false,
      'operation_id', v_operation_id, 'conversion_id', v_conversion_id,
      'classification', v_classification,
      'item', pg_catalog.jsonb_build_object(
        'id', v_item_after.id, 'status', v_item_after.status, 'version', v_item_after.version,
        'ledger_mode', v_item_after.ledger_mode, 'projected_ledger_mode', 'linked',
        'requested_amount', v_item_after.requested_amount,
        'approved_amount', v_item_after.approved_amount,
        'actual_amount', v_item_after.actual_amount,
        'has_item_receipt', v_has_item_receipt),
      'legacy_virtual', v_legacy_virtual,
      'transactions', v_transactions,
      'report_delta', v_delta,
      'wallet_balances_unchanged', true,
      'warnings', v_warnings,
      'blockers', '[]'::jsonb,
      'can_execute', true,
      'reason_required', true,
      'self_involved', v_self_involved
    );
  EXCEPTION
    -- Engine conflicts never surface as class 40; a unique violation (UUID
    -- collision or a pre-existing conversion row) is a conflict too.
    WHEN deadlock_detected OR serialization_failure OR unique_violation THEN
      RAISE EXCEPTION 'subsidy_conversion_conflict' USING ERRCODE = '55000';
    WHEN invalid_text_representation OR numeric_value_out_of_range
      OR invalid_datetime_format OR datetime_field_overflow
      OR string_data_right_truncation THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END;
END;
$$;

ALTER FUNCTION public.convert_subsidy_to_linked(uuid, public.subsidy_status, integer, jsonb, jsonb, text, boolean) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.convert_subsidy_to_linked(uuid, public.subsidy_status, integer, jsonb, jsonb, text, boolean)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.convert_subsidy_to_linked(uuid, public.subsidy_status, integer, jsonb, jsonb, text, boolean)
  TO authenticated;
COMMENT ON FUNCTION public.convert_subsidy_to_linked(uuid, public.subsidy_status, integer, jsonb, jsonb, text, boolean) IS
  'PR8: converts one current-fiscal-year legacy_virtual subsidy item to linked, optionally attaching existing expense transactions as purchases. Dry-run previews work with the feature flag off; execution requires it. Never creates transactions, grants or filings.';

-- ---------------------------------------------------------------------------
-- Q6 = A, 7c N2: explain the duplicate helper instead of merging it.
-- ---------------------------------------------------------------------------
COMMENT ON FUNCTION private.transaction_has_any_grant_link(uuid) IS
  'Same body as private.subsidy_grant_has_link (PR7 7a), kept separate on purpose: this helper is called by the SECURITY INVOKER Data API guard a_guard_subsidy_grant_direct_writes and therefore needs EXECUTE for authenticated and anon, while the 7a helper stays closed to every API role (it serves only definer code). Do not merge them or open the 7a ACL.';

-- ---------------------------------------------------------------------------
-- Post-conditions (PR6c/7a/7c pattern). A migration written after the flag is
-- flipped must not copy the flag or business-state assertions below.
-- ---------------------------------------------------------------------------
DO $verify$
DECLARE
  v_proc record;
  v_distribution jsonb;
BEGIN
  -- Exactly one overload of each public RPC, owned by postgres, with an
  -- empty search_path and EXECUTE for authenticated only.
  FOR v_proc IN
    SELECT p.proname, p.prosecdef, p.proconfig, pg_catalog.pg_get_userbyid(p.proowner) AS owner,
      (SELECT count(*) FROM pg_catalog.pg_proc AS q
       WHERE q.pronamespace = p.pronamespace AND q.proname = p.proname) AS overloads,
      p.oid
    FROM pg_catalog.pg_proc AS p
    JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN ('convert_subsidy_to_linked', 'get_subsidy_conversion_inventory')
  LOOP
    IF v_proc.overloads <> 1 OR v_proc.owner <> 'postgres'
      OR v_proc.proconfig IS DISTINCT FROM ARRAY['search_path=""']
      OR v_proc.prosecdef IS DISTINCT FROM (v_proc.proname = 'convert_subsidy_to_linked')
      OR NOT pg_catalog.has_function_privilege('authenticated', v_proc.oid, 'EXECUTE')
      OR pg_catalog.has_function_privilege('anon', v_proc.oid, 'EXECUTE')
      OR pg_catalog.has_function_privilege('service_role', v_proc.oid, 'EXECUTE')
    THEN
      RAISE EXCEPTION 'PR8a catalog check failed for %', v_proc.proname;
    END IF;
  END LOOP;
  IF (SELECT count(*) FROM pg_catalog.pg_proc AS p
      JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public'
        AND p.proname IN ('convert_subsidy_to_linked', 'get_subsidy_conversion_inventory')) <> 2
  THEN
    RAISE EXCEPTION 'PR8a expected exactly two public conversion RPCs';
  END IF;
  IF (SELECT count(*) FROM pg_catalog.pg_proc AS p
      JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'set_subsidy_status') <> 1
  THEN
    RAISE EXCEPTION 'PR8a must preserve exactly one set_subsidy_status overload';
  END IF;

  -- Conversion record: RLS on, SELECT for authenticated only, both
  -- immutability triggers enabled.
  IF NOT (SELECT c.relrowsecurity FROM pg_catalog.pg_class AS c
          WHERE c.oid = 'public.subsidy_item_conversions'::regclass)
  THEN
    RAISE EXCEPTION 'PR8a expects RLS on subsidy_item_conversions';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM pg_catalog.pg_class AS c, LATERAL pg_catalog.aclexplode(c.relacl) AS a
    WHERE c.oid = 'public.subsidy_item_conversions'::regclass
      AND a.grantee <> c.relowner
      AND NOT (a.grantee = 'authenticated'::regrole AND a.privilege_type = 'SELECT')
  ) OR NOT pg_catalog.has_table_privilege('authenticated', 'public.subsidy_item_conversions', 'SELECT')
  THEN
    RAISE EXCEPTION 'PR8a expects only SELECT for authenticated on subsidy_item_conversions';
  END IF;
  IF (SELECT count(*) FROM pg_catalog.pg_trigger AS t
      WHERE t.tgrelid = 'public.subsidy_item_conversions'::regclass
        AND t.tgname IN ('subsidy_item_conversions_immutable', 'subsidy_item_conversions_no_truncate')
        AND t.tgenabled = 'O') <> 2
  THEN
    RAISE EXCEPTION 'PR8a expects both immutability triggers on subsidy_item_conversions';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_constraint AS con
    WHERE con.conrelid = 'public.subsidy_item_conversions'::regclass
      AND con.contype = 'f'
      AND con.conkey @> ARRAY[(SELECT att.attnum FROM pg_catalog.pg_attribute AS att
        WHERE att.attrelid = 'public.subsidy_item_conversions'::regclass
          AND att.attname = 'subsidy_item_id')]
  ) THEN
    RAISE EXCEPTION 'PR8a expects no foreign key on subsidy_item_conversions.subsidy_item_id';
  END IF;

  -- No business state changed.
  IF EXISTS (SELECT 1 FROM public.subsidy_item_conversions) THEN
    RAISE EXCEPTION 'PR8a unexpectedly created a conversion record';
  END IF;
  SELECT COALESCE(pg_catalog.jsonb_object_agg(d.ledger_mode, d.items), '{}'::jsonb)
  INTO v_distribution
  FROM (
    SELECT si.ledger_mode, count(*) AS items
    FROM public.subsidy_items AS si
    GROUP BY si.ledger_mode
  ) AS d;
  IF v_distribution IS DISTINCT FROM pg_catalog.current_setting('pr8.ledger_mode_distribution')::jsonb THEN
    RAISE EXCEPTION 'PR8a unexpectedly changed the subsidy item ledger modes';
  END IF;

  IF (SELECT sc.value FROM public.system_config AS sc
      WHERE sc.key = 'subsidy_linked_ledger_enabled') IS DISTINCT FROM 'false'
  THEN
    RAISE EXCEPTION 'PR8a must leave the linked ledger flag false';
  END IF;
END;
$verify$;

COMMIT;
