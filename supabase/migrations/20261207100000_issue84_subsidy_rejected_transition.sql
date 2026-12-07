-- Issue #84: enforce in the database that a subsidy item becomes 'rejected'
-- (却下) only from 'accounting_received' (受付済). The server action already
-- checks this, but accounting and admin users could bypass it with a direct
-- Data API update because the guard returned early for privileged writers.
--
-- The function body is the latest definition from
-- 20261204100000_subsidy_pr1_status_fixes.sql with two checks added before
-- the privileged early return. CREATE OR REPLACE keeps the trigger, owner,
-- ACL and SECURITY INVOKER attribute unchanged.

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
  -- Business invariant for every role that fires this trigger (accounting,
  -- admin, service_role and migration owners included): an item may enter
  -- 'rejected' only from 'accounting_received'. Every other status move,
  -- including backwards moves out of 'rejected', stays unrestricted here.
  IF TG_OP = 'UPDATE'
    AND NEW.status = 'rejected'
    AND OLD.status IS DISTINCT FROM NEW.status
    AND OLD.status IS DISTINCT FROM 'accounting_received'
  THEN
    RAISE EXCEPTION 'subsidy_items: rejected is only reachable from accounting_received'
      USING ERRCODE = '42501';
  END IF;

  -- A Data API caller cannot create an item that is already rejected, since
  -- that would skip the accounting_received step. Seed and service-role
  -- inserts are left alone.
  IF TG_OP = 'INSERT'
    AND NEW.status = 'rejected'
    AND current_user IN ('authenticated', 'anon')
  THEN
    RAISE EXCEPTION 'subsidy_items: rejected is only reachable from accounting_received'
      USING ERRCODE = '42501';
  END IF;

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
