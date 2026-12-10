-- Issue #66: every transaction must belong to a fiscal year.
--
-- Rows with fiscal_year_id = NULL vanish from the ledger, which filters by
-- fiscal year. create_transfer was the last write path that could still
-- insert such rows: it now refuses a date no fiscal year covers. The column
-- is then made NOT NULL so no future write path can reintroduce them.
--
-- No backfill: guessing a year for an orphaned row would silently move money
-- between fiscal years. If any NULL row exists the migration stops and the row
-- must be corrected by hand first.

-- Body copied from the live definition (20261204140000 plus the Tier 7 guard
-- injected by 20261204180000). Only the fiscal-year check is new.
CREATE OR REPLACE FUNCTION public.create_transfer(
  p_date date,
  p_amount integer,
  p_from_account_id uuid,
  p_to_account_id uuid,
  p_description text,
  p_receipt_url text DEFAULT NULL,
  p_remarks text DEFAULT NULL,
  p_created_by uuid DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_transfer_id uuid := pg_catalog.gen_random_uuid();
  v_club_group_id uuid;
  v_fiscal_year_id integer;
  v_created_by uuid := COALESCE(auth.uid(), p_created_by);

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

  IF auth.uid() IS NOT NULL AND NOT public.is_accounting_or_admin() THEN
    RAISE EXCEPTION 'Insufficient privileges to create a transfer';
  END IF;
  IF p_from_account_id = p_to_account_id THEN
    RAISE EXCEPTION 'Source and destination accounts must be different';
  END IF;
  IF p_amount <= 0 THEN
    RAISE EXCEPTION 'Transfer amount must be positive';
  END IF;

  SELECT id INTO v_club_group_id
  FROM public.accounting_groups
  WHERE type = 'club'
  LIMIT 1;
  IF v_club_group_id IS NULL THEN
    RAISE EXCEPTION 'Club-wide accounting group not found';
  END IF;

  SELECT year INTO v_fiscal_year_id
  FROM public.fiscal_years
  WHERE start_date <= p_date AND end_date >= p_date
  LIMIT 1;
  IF v_fiscal_year_id IS NULL THEN
    RAISE EXCEPTION 'No fiscal year covers the transfer date' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.transactions (
    id, date, amount, description, accounting_group_id,
    fiscal_year_id, financial_account_id, transaction_kind, transfer_id,
    receipt_url, remarks, created_by, approval_status, approved_by, approved_at
  ) VALUES (
    pg_catalog.gen_random_uuid(), p_date, -p_amount, p_description, v_club_group_id,
    v_fiscal_year_id, p_from_account_id, 'transfer', v_transfer_id,
    p_receipt_url, p_remarks, v_created_by, 'approved', v_created_by, now()
  ), (
    pg_catalog.gen_random_uuid(), p_date, p_amount, p_description, v_club_group_id,
    v_fiscal_year_id, p_to_account_id, 'transfer', v_transfer_id,
    p_receipt_url, p_remarks, v_created_by, 'approved', v_created_by, now()
  );

  RETURN v_transfer_id;
END;
$function$;

-- CREATE OR REPLACE keeps the owner and ACL; restate the restricted RPC
-- surface so this migration is self-describing.
REVOKE EXECUTE ON FUNCTION public.create_transfer(DATE, INTEGER, UUID, UUID, TEXT, TEXT, TEXT, UUID)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_transfer(DATE, INTEGER, UUID, UUID, TEXT, TEXT, TEXT, UUID)
  TO authenticated, service_role;

-- Fail with an explicit message instead of the generic NOT NULL violation, so
-- an operator knows the rows must be corrected by hand (never guessed).
DO $check$
DECLARE
  v_orphans bigint;
BEGIN
  SELECT count(*) INTO v_orphans
  FROM public.transactions
  WHERE fiscal_year_id IS NULL;
  IF v_orphans > 0 THEN
    RAISE EXCEPTION 'transactions has % row(s) without fiscal_year_id; assign their fiscal year manually before applying this migration', v_orphans;
  END IF;
END;
$check$;

ALTER TABLE public.transactions
  ALTER COLUMN fiscal_year_id SET NOT NULL;
