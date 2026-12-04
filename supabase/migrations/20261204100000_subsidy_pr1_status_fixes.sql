-- PR1: keep the legacy subsidy ledger and applicant write rules aligned with
-- the confirmed status specification. No ledger model or transaction schema
-- changes are made here.

-- Keep the latest get_budget_usage definition from 20260612120000 unchanged
-- except for including receipt_received in its legacy virtual subsidy rows.
CREATE OR REPLACE FUNCTION public.get_budget_usage(p_fiscal_year_id integer)
RETURNS TABLE(accounting_group_id uuid, expenses numeric, pending numeric, income numeric)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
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
    ), 0) AS expenses,
    COALESCE(SUM(
      CASE
        WHEN approval_status IN ('pending', 'accepted', 'approved') AND amount < 0 THEN ABS(amount)
        ELSE 0
      END
    ), 0) AS pending,
    COALESCE(SUM(
      CASE
        WHEN amount > 0 AND approval_status NOT IN ('rejected') THEN amount
        ELSE 0
      END
    ), 0) AS income
  FROM all_rows
  WHERE all_rows.accounting_group_id IS NOT NULL
  GROUP BY all_rows.accounting_group_id;
$$;

-- Applicant updates are allowed only while pending or approved. The column
-- guard below permits the approved-state receipt and remarks edits.
DROP POLICY IF EXISTS "subsidy_items_update_own" ON public.subsidy_items;
CREATE POLICY "subsidy_items_update_own"
  ON public.subsidy_items FOR UPDATE
  TO authenticated
  USING (
    applicant_id = auth.uid()
    AND status IN ('pending', 'approved')
    AND deleted_at IS NULL
  )
  WITH CHECK (
    applicant_id = auth.uid()
    AND status IN ('pending', 'approved')
    AND deleted_at IS NULL
  );

-- Keep the existing pending allowlist. Approved items have a narrower
-- allowlist containing only receipt_url and remarks (plus updated_at, which is
-- maintained by the database's update timestamp trigger).
CREATE OR REPLACE FUNCTION public.guard_subsidy_items_write()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  pending_owner_editable CONSTANT TEXT[] := ARRAY[
    'category', 'term', 'expense_type', 'income_type', 'date',
    'accounting_group_id', 'name', 'requested_amount', 'justification',
    'usage_period', 'remarks', 'evidence_url', 'updated_at'
  ];
  approved_owner_editable CONSTANT TEXT[] := ARRAY[
    'receipt_url', 'remarks', 'updated_at'
  ];
BEGIN
  IF NOT public.is_restricted_api_writer() THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF NEW.applicant_id IS DISTINCT FROM auth.uid()
      OR NEW.status IS DISTINCT FROM 'pending'
      OR NEW.approved_amount IS NOT NULL
      OR COALESCE(NEW.actual_amount, 0) <> 0
      OR NEW.receipt_url IS NOT NULL
      OR NEW.receipt_date IS NOT NULL
      OR NEW.deleted_at IS NOT NULL
    THEN
      RAISE EXCEPTION 'subsidy_items: protected column set on insert'
        USING ERRCODE = '42501';
    END IF;
  ELSIF OLD.status = 'pending' THEN
    IF (to_jsonb(NEW) - pending_owner_editable)
      IS DISTINCT FROM (to_jsonb(OLD) - pending_owner_editable)
    THEN
      RAISE EXCEPTION 'subsidy_items: protected column changed'
        USING ERRCODE = '42501';
    END IF;
  ELSIF OLD.status = 'approved' THEN
    IF (to_jsonb(NEW) - approved_owner_editable)
      IS DISTINCT FROM (to_jsonb(OLD) - approved_owner_editable)
    THEN
      RAISE EXCEPTION 'subsidy_items: protected column changed'
        USING ERRCODE = '42501';
    END IF;
  ELSE
    RAISE EXCEPTION 'subsidy_items: status is not applicant-editable'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.evidence_url IS NOT NULL
    AND (TG_OP = 'INSERT' OR NEW.evidence_url IS DISTINCT FROM OLD.evidence_url)
    AND NOT public.is_receipt_path_owned_by_caller(NEW.evidence_url)
  THEN
    RAISE EXCEPTION 'subsidy_items: evidence_url outside caller prefix'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.receipt_url IS NOT NULL
    AND (TG_OP = 'INSERT' OR NEW.receipt_url IS DISTINCT FROM OLD.receipt_url)
    AND NOT public.is_receipt_path_owned_by_caller(NEW.receipt_url)
  THEN
    RAISE EXCEPTION 'subsidy_items: receipt_url outside caller prefix'
      USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$$;
