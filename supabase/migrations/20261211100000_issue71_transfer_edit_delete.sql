-- Issue #71: edit and delete a fund transfer (two legs) as one unit.
--
-- 1. private.accounting_system_user_id(): resolve the shared 会計 system user.
-- 2. create_transfer stores that user as applicant and approver (the real actor
--    stays in audit_logs.changed_by), requires active wallets, and limits
--    non-admin callers to the current fiscal year.
-- 3. update_transfer / delete_transfer: atomic RPCs over both legs with
--    optimistic version checks, row locks and a consistency check.
-- 4. guard_transfer_legs: direct writes to a single transfer leg by API roles
--    are refused, so the RPCs are the only way to touch a transfer.
-- 5. Backfill: existing transfer legs get the 会計 system user. Legacy pending
--    legs keep their status; only their applicant is rewritten.
--
-- Compatible with the deployed app: create_transfer keeps its signature and
-- the new RPCs are additive.

BEGIN;

-- ---------------------------------------------------------------------------
-- 1. Accounting system user resolution
-- ---------------------------------------------------------------------------

-- Resolves system_config.accounting_user_id, then the fixed fallback in
-- lib/system-config.shared.ts, and the profile must exist (FK target). The app
-- resolves system_config, then the ACCOUNTING_SYSTEM_USER_ID env var, then the
-- same fallback; the database cannot see the env var, so a deployment that
-- relies on it must keep system_config.accounting_user_id in sync.
CREATE FUNCTION private.accounting_system_user_id()
RETURNS uuid
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_id uuid;
BEGIN
  SELECT COALESCE(
    (SELECT c.value::uuid FROM public.system_config AS c WHERE c.key = 'accounting_user_id'),
    '9701edd2-bd9d-4d57-9dd6-7235686103bf'::uuid
  ) INTO v_id;

  IF NOT EXISTS (SELECT 1 FROM public.profiles AS p WHERE p.id = v_id) THEN
    RAISE EXCEPTION 'Accounting system user not configured' USING ERRCODE = 'P0002';
  END IF;

  RETURN v_id;
END;
$$;

ALTER FUNCTION private.accounting_system_user_id() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.accounting_system_user_id()
  FROM PUBLIC, anon, authenticated, service_role;

COMMENT ON FUNCTION private.accounting_system_user_id() IS
  'Issue #71: id of the shared 会計 system user (system_config.accounting_user_id, with the app fallback). Raises P0002 when no such profile exists. Called only by the transfer RPCs.';

-- ---------------------------------------------------------------------------
-- 2. Fail-closed precheck (runs before anything is changed)
-- ---------------------------------------------------------------------------

-- A database without transfer legs (for example a fresh reset, where the seed
-- creates the accounting profile after the migrations) has nothing to
-- backfill; create_transfer then reports the missing profile when it is used.
DO $precheck$
DECLARE
  v_acct uuid;
  v_legs bigint;
  v_broken bigint;
BEGIN
  SELECT count(*) INTO v_legs
  FROM public.transactions
  WHERE transaction_kind = 'transfer' OR transfer_id IS NOT NULL;
  IF v_legs = 0 THEN
    RETURN;
  END IF;

  SELECT COALESCE(
    (SELECT c.value::uuid FROM public.system_config AS c WHERE c.key = 'accounting_user_id'),
    '9701edd2-bd9d-4d57-9dd6-7235686103bf'::uuid
  ) INTO v_acct;
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = v_acct) THEN
    RAISE EXCEPTION 'Issue #71: accounting system user profile % does not exist; create it (or fix system_config.accounting_user_id) before applying this migration', v_acct;
  END IF;

  SELECT count(*) INTO v_broken
  FROM (
    SELECT transfer_id
    FROM public.transactions
    WHERE (transaction_kind = 'transfer' OR transfer_id IS NOT NULL)
      AND deleted_at IS NULL
    GROUP BY transfer_id
    HAVING transfer_id IS NULL
      OR count(*) <> 2
      OR sum(amount) <> 0
      OR count(DISTINCT date) > 1
      OR count(DISTINCT fiscal_year_id) > 1
      OR count(*) FILTER (WHERE transaction_kind <> 'transfer') > 0
  ) AS g;
  IF v_broken > 0 THEN
    RAISE EXCEPTION 'Issue #71: % inconsistent transfer group(s) found; repair them by hand before applying this migration', v_broken;
  END IF;
END;
$precheck$;

-- ---------------------------------------------------------------------------
-- 3. create_transfer: 会計 attribution, active wallets, current-year rule
-- ---------------------------------------------------------------------------

-- Body copied from 20261210140000; p_created_by stays for compatibility and
-- is ignored.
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
  v_is_current boolean;
  v_acct uuid;
  v_wallet uuid;
  v_wallet_active boolean;
BEGIN
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'Password change required' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NOT NULL AND public.is_tier7() THEN
    RAISE EXCEPTION 'Tier 7 users cannot perform financial or administrative mutations' USING ERRCODE = '42501';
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

  SELECT fy.year, fy.is_current INTO v_fiscal_year_id, v_is_current
  FROM public.fiscal_years AS fy
  WHERE fy.start_date <= p_date AND fy.end_date >= p_date
  LIMIT 1;
  IF v_fiscal_year_id IS NULL THEN
    RAISE EXCEPTION 'No fiscal year covers the transfer date' USING ERRCODE = '22023';
  END IF;
  -- Accounting works on the current fiscal year only; admins on any year.
  IF auth.uid() IS NOT NULL AND NOT public.is_admin() AND v_is_current IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'transfer_past_fiscal_year' USING ERRCODE = '42501';
  END IF;

  FOREACH v_wallet IN ARRAY ARRAY[p_from_account_id, p_to_account_id] LOOP
    SELECT ws.is_active INTO v_wallet_active
    FROM private.transaction_wallet_guard_state(v_wallet) AS ws;
    IF v_wallet_active IS DISTINCT FROM true THEN
      RAISE EXCEPTION 'Transfer wallet must be active' USING ERRCODE = '22023';
    END IF;
  END LOOP;

  v_acct := private.accounting_system_user_id();

  INSERT INTO public.transactions (
    id, date, amount, description, accounting_group_id,
    fiscal_year_id, financial_account_id, transaction_kind, transfer_id,
    receipt_url, remarks, created_by, approval_status, approved_by, approved_at
  ) VALUES (
    pg_catalog.gen_random_uuid(), p_date, -p_amount, p_description, v_club_group_id,
    v_fiscal_year_id, p_from_account_id, 'transfer', v_transfer_id,
    p_receipt_url, p_remarks, v_acct, 'approved', v_acct, now()
  ), (
    pg_catalog.gen_random_uuid(), p_date, p_amount, p_description, v_club_group_id,
    v_fiscal_year_id, p_to_account_id, 'transfer', v_transfer_id,
    p_receipt_url, p_remarks, v_acct, 'approved', v_acct, now()
  );

  RETURN v_transfer_id;
END;
$function$;

REVOKE EXECUTE ON FUNCTION public.create_transfer(DATE, INTEGER, UUID, UUID, TEXT, TEXT, TEXT, UUID)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_transfer(DATE, INTEGER, UUID, UUID, TEXT, TEXT, TEXT, UUID)
  TO authenticated, service_role;

COMMENT ON FUNCTION public.create_transfer(DATE, INTEGER, UUID, UUID, TEXT, TEXT, TEXT, UUID) IS
  'Creates both legs of a club fund transfer, attributed to the shared 会計 system user (p_created_by is ignored; the real actor is in audit_logs.changed_by). Non-admin callers are limited to the current fiscal year; both wallets must be active.';

-- ---------------------------------------------------------------------------
-- 4. update_transfer
-- ---------------------------------------------------------------------------

CREATE FUNCTION public.update_transfer(
  p_transfer_id uuid,
  p_expected_from_version integer,
  p_expected_to_version integer,
  p_date date,
  p_amount integer,
  p_from_account_id uuid,
  p_to_account_id uuid,
  p_description text,
  p_remarks text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_admin boolean;
  v_legs integer;
  v_out public.transactions%ROWTYPE;
  v_in public.transactions%ROWTYPE;
  v_old_fy_current boolean;
  v_new_fiscal_year integer;
  v_new_fy_current boolean;
  v_description text := pg_catalog.btrim(p_description);
  v_remarks text := NULLIF(pg_catalog.btrim(p_remarks), '');
  v_wallet_active boolean;
BEGIN
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'Password change required' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NOT NULL AND public.is_tier7() THEN
    RAISE EXCEPTION 'Tier 7 users cannot perform financial or administrative mutations' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NULL OR auth.role() IS DISTINCT FROM 'authenticated' THEN
    RAISE EXCEPTION 'Authenticated user required' USING ERRCODE = '42501';
  END IF;
  IF NOT public.is_accounting_or_admin() THEN
    RAISE EXCEPTION 'Insufficient privileges to update a transfer' USING ERRCODE = '42501';
  END IF;

  IF p_transfer_id IS NULL OR p_date IS NULL OR p_amount IS NULL
    OR p_from_account_id IS NULL OR p_to_account_id IS NULL
    OR p_expected_from_version IS NULL OR p_expected_to_version IS NULL
  THEN
    RAISE EXCEPTION 'Transfer input is incomplete' USING ERRCODE = '22023';
  END IF;
  IF p_from_account_id = p_to_account_id THEN
    RAISE EXCEPTION 'Source and destination accounts must be different' USING ERRCODE = '22023';
  END IF;
  IF p_amount <= 0 THEN
    RAISE EXCEPTION 'Transfer amount must be positive' USING ERRCODE = '22023';
  END IF;
  IF v_description IS NULL OR v_description = '' THEN
    RAISE EXCEPTION 'Transfer description is required' USING ERRCODE = '22023';
  END IF;

  -- Lock both legs in id order; the reads below run after the lock.
  PERFORM 1 FROM public.transactions AS t
  WHERE t.transfer_id = p_transfer_id AND t.deleted_at IS NULL
  ORDER BY t.id
  FOR UPDATE;

  SELECT count(*) INTO v_legs FROM public.transactions AS t
  WHERE t.transfer_id = p_transfer_id AND t.deleted_at IS NULL;
  IF v_legs = 0 THEN
    RAISE EXCEPTION 'transfer_not_found' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_out FROM public.transactions AS t
  WHERE t.transfer_id = p_transfer_id AND t.deleted_at IS NULL AND t.amount < 0;
  SELECT * INTO v_in FROM public.transactions AS t
  WHERE t.transfer_id = p_transfer_id AND t.deleted_at IS NULL AND t.amount > 0;

  IF v_legs <> 2
    OR v_out.id IS NULL OR v_in.id IS NULL
    OR v_out.transaction_kind <> 'transfer' OR v_in.transaction_kind <> 'transfer'
    OR v_out.amount + v_in.amount <> 0
    OR v_out.date <> v_in.date
    OR v_out.fiscal_year_id <> v_in.fiscal_year_id
    OR v_out.accounting_group_id <> v_in.accounting_group_id
    OR NOT EXISTS (
      SELECT 1 FROM public.accounting_groups AS g
      WHERE g.id = v_out.accounting_group_id AND g.type = 'club'
    )
  THEN
    RAISE EXCEPTION 'transfer_inconsistent' USING ERRCODE = '55000';
  END IF;

  IF v_out.version <> p_expected_from_version OR v_in.version <> p_expected_to_version THEN
    RAISE EXCEPTION 'transfer_conflict' USING ERRCODE = '55000';
  END IF;

  SELECT fy.year, fy.is_current INTO v_new_fiscal_year, v_new_fy_current
  FROM public.fiscal_years AS fy
  WHERE fy.start_date <= p_date AND fy.end_date >= p_date
  LIMIT 1;
  IF v_new_fiscal_year IS NULL THEN
    RAISE EXCEPTION 'No fiscal year covers the transfer date' USING ERRCODE = '22023';
  END IF;

  v_admin := public.is_admin();
  IF NOT v_admin THEN
    SELECT fy.is_current INTO v_old_fy_current
    FROM public.fiscal_years AS fy WHERE fy.year = v_out.fiscal_year_id;
    IF v_old_fy_current IS DISTINCT FROM true OR v_new_fy_current IS DISTINCT FROM true THEN
      RAISE EXCEPTION 'transfer_past_fiscal_year' USING ERRCODE = '42501';
    END IF;
  END IF;

  -- Changed wallets must be active; an unchanged inactive wallet stays valid.
  IF p_from_account_id IS DISTINCT FROM v_out.financial_account_id THEN
    SELECT ws.is_active INTO v_wallet_active
    FROM private.transaction_wallet_guard_state(p_from_account_id) AS ws;
    IF v_wallet_active IS DISTINCT FROM true THEN
      RAISE EXCEPTION 'Transfer wallet must be active' USING ERRCODE = '22023';
    END IF;
  END IF;
  IF p_to_account_id IS DISTINCT FROM v_in.financial_account_id THEN
    SELECT ws.is_active INTO v_wallet_active
    FROM private.transaction_wallet_guard_state(p_to_account_id) AS ws;
    IF v_wallet_active IS DISTINCT FROM true THEN
      RAISE EXCEPTION 'Transfer wallet must be active' USING ERRCODE = '22023';
    END IF;
  END IF;

  UPDATE public.transactions AS t
  SET date = p_date,
      fiscal_year_id = v_new_fiscal_year,
      amount = -p_amount,
      financial_account_id = p_from_account_id,
      description = v_description,
      remarks = v_remarks
  WHERE t.id = v_out.id;

  UPDATE public.transactions AS t
  SET date = p_date,
      fiscal_year_id = v_new_fiscal_year,
      amount = p_amount,
      financial_account_id = p_to_account_id,
      description = v_description,
      remarks = v_remarks
  WHERE t.id = v_in.id;

  RETURN p_transfer_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.update_transfer(UUID, INTEGER, INTEGER, DATE, INTEGER, UUID, UUID, TEXT, TEXT)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.update_transfer(UUID, INTEGER, INTEGER, DATE, INTEGER, UUID, UUID, TEXT, TEXT)
  TO authenticated;

ALTER FUNCTION public.update_transfer(UUID, INTEGER, INTEGER, DATE, INTEGER, UUID, UUID, TEXT, TEXT) OWNER TO postgres;

COMMENT ON FUNCTION public.update_transfer(UUID, INTEGER, INTEGER, DATE, INTEGER, UUID, UUID, TEXT, TEXT) IS
  'Issue #71: edits both legs of a transfer atomically (date, amount, wallets, description, remarks). Optimistic version check on both legs (55000 transfer_conflict); accounting only in the current fiscal year, admins in any year.';

-- ---------------------------------------------------------------------------
-- 5. delete_transfer
-- ---------------------------------------------------------------------------

CREATE FUNCTION public.delete_transfer(
  p_transfer_id uuid,
  p_expected_from_version integer,
  p_expected_to_version integer
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_legs integer;
  v_out public.transactions%ROWTYPE;
  v_in public.transactions%ROWTYPE;
  v_fy_current boolean;
BEGIN
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'Password change required' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NOT NULL AND public.is_tier7() THEN
    RAISE EXCEPTION 'Tier 7 users cannot perform financial or administrative mutations' USING ERRCODE = '42501';
  END IF;
  IF auth.uid() IS NULL OR auth.role() IS DISTINCT FROM 'authenticated' THEN
    RAISE EXCEPTION 'Authenticated user required' USING ERRCODE = '42501';
  END IF;
  IF NOT public.is_accounting_or_admin() THEN
    RAISE EXCEPTION 'Insufficient privileges to delete a transfer' USING ERRCODE = '42501';
  END IF;

  IF p_transfer_id IS NULL OR p_expected_from_version IS NULL OR p_expected_to_version IS NULL THEN
    RAISE EXCEPTION 'Transfer input is incomplete' USING ERRCODE = '22023';
  END IF;

  PERFORM 1 FROM public.transactions AS t
  WHERE t.transfer_id = p_transfer_id AND t.deleted_at IS NULL
  ORDER BY t.id
  FOR UPDATE;

  SELECT count(*) INTO v_legs FROM public.transactions AS t
  WHERE t.transfer_id = p_transfer_id AND t.deleted_at IS NULL;
  IF v_legs = 0 THEN
    RAISE EXCEPTION 'transfer_not_found' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_out FROM public.transactions AS t
  WHERE t.transfer_id = p_transfer_id AND t.deleted_at IS NULL AND t.amount < 0;
  SELECT * INTO v_in FROM public.transactions AS t
  WHERE t.transfer_id = p_transfer_id AND t.deleted_at IS NULL AND t.amount > 0;

  IF v_legs <> 2
    OR v_out.id IS NULL OR v_in.id IS NULL
    OR v_out.transaction_kind <> 'transfer' OR v_in.transaction_kind <> 'transfer'
    OR v_out.amount + v_in.amount <> 0
    OR v_out.date <> v_in.date
    OR v_out.fiscal_year_id <> v_in.fiscal_year_id
    OR v_out.accounting_group_id <> v_in.accounting_group_id
    OR NOT EXISTS (
      SELECT 1 FROM public.accounting_groups AS g
      WHERE g.id = v_out.accounting_group_id AND g.type = 'club'
    )
  THEN
    RAISE EXCEPTION 'transfer_inconsistent' USING ERRCODE = '55000';
  END IF;

  IF v_out.version <> p_expected_from_version OR v_in.version <> p_expected_to_version THEN
    RAISE EXCEPTION 'transfer_conflict' USING ERRCODE = '55000';
  END IF;

  IF NOT public.is_admin() THEN
    SELECT fy.is_current INTO v_fy_current
    FROM public.fiscal_years AS fy WHERE fy.year = v_out.fiscal_year_id;
    IF v_fy_current IS DISTINCT FROM true THEN
      RAISE EXCEPTION 'transfer_past_fiscal_year' USING ERRCODE = '42501';
    END IF;
  END IF;

  DELETE FROM public.transactions AS t WHERE t.id IN (v_out.id, v_in.id);

  RETURN 2;
END;
$function$;

REVOKE ALL ON FUNCTION public.delete_transfer(UUID, INTEGER, INTEGER)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.delete_transfer(UUID, INTEGER, INTEGER)
  TO authenticated;

ALTER FUNCTION public.delete_transfer(UUID, INTEGER, INTEGER) OWNER TO postgres;

COMMENT ON FUNCTION public.delete_transfer(UUID, INTEGER, INTEGER) IS
  'Issue #71: physically deletes both legs of a transfer atomically (the row audit trigger keeps the DELETE snapshots). Optimistic version check on both legs; accounting only in the current fiscal year, admins in any year.';

-- ---------------------------------------------------------------------------
-- 6. Guard: transfer legs change only through the transfer RPCs
-- ---------------------------------------------------------------------------

-- SECURITY INVOKER: the definer RPCs (create/update/delete_transfer,
-- delete_group_year_data) run as postgres and pass; direct API writes do not.
-- service_role and postgres stay trusted, like guard_transactions_write.
CREATE FUNCTION private.guard_transfer_legs()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  IF current_user NOT IN ('authenticated', 'anon') THEN
    IF TG_OP = 'DELETE' THEN
      RETURN OLD;
    END IF;
    RETURN NEW;
  END IF;

  IF TG_OP IN ('UPDATE', 'DELETE')
    AND (OLD.transaction_kind = 'transfer' OR OLD.transfer_id IS NOT NULL)
  THEN
    RAISE EXCEPTION 'transactions: transfer legs change only through transfer RPCs'
      USING ERRCODE = '42501';
  END IF;

  IF TG_OP IN ('INSERT', 'UPDATE')
    AND (NEW.transaction_kind = 'transfer' OR NEW.transfer_id IS NOT NULL)
  THEN
    RAISE EXCEPTION 'transactions: transfer legs change only through transfer RPCs'
      USING ERRCODE = '42501';
  END IF;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$$;

ALTER FUNCTION private.guard_transfer_legs() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.guard_transfer_legs()
  FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER guard_transfer_legs
  BEFORE INSERT OR UPDATE OR DELETE ON public.transactions
  FOR EACH ROW
  EXECUTE FUNCTION private.guard_transfer_legs();

COMMENT ON FUNCTION private.guard_transfer_legs() IS
  'Issue #71: refuses direct INSERT/UPDATE/DELETE of transfer legs by authenticated/anon, so a single leg can never be written; the transfer RPCs run as postgres and pass.';

-- ---------------------------------------------------------------------------
-- 7. Backfill: existing transfer legs are attributed to 会計
-- ---------------------------------------------------------------------------

-- Kept as a function so the pgTAP suite can exercise the exact statement the
-- migration runs. It rewrites only applicant/approver: statuses are untouched,
-- so legacy pending legs stay pending (and keep no approver) and wallet
-- balances do not move. Returns the number of rewritten legs.
CREATE FUNCTION private.attribute_transfer_legs_to_accounting()
RETURNS bigint
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_acct uuid := private.accounting_system_user_id();
  v_updated bigint;
BEGIN
  UPDATE public.transactions
  SET created_by = v_acct,
      approved_by = CASE WHEN approval_status = 'approved' THEN v_acct ELSE approved_by END
  WHERE transaction_kind = 'transfer'
    AND (
      created_by IS DISTINCT FROM v_acct
      OR (approval_status = 'approved' AND approved_by IS DISTINCT FROM v_acct)
    );
  GET DIAGNOSTICS v_updated = ROW_COUNT;
  RETURN v_updated;
END;
$$;

ALTER FUNCTION private.attribute_transfer_legs_to_accounting() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.attribute_transfer_legs_to_accounting()
  FROM PUBLIC, anon, authenticated, service_role;

COMMENT ON FUNCTION private.attribute_transfer_legs_to_accounting() IS
  'Issue #71: one-time backfill, safe to repeat. Sets created_by (and approved_by on approved legs) of every transfer leg to the 会計 system user.';

-- Runs as the migration owner without a JWT, so the audit rows carry
-- actor_kind ''unknown''. A database without transfer legs has nothing to do
-- (and, right after a reset, no accounting profile yet).
DO $backfill$
DECLARE
  v_remaining bigint;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.transactions
    WHERE transaction_kind = 'transfer' OR transfer_id IS NOT NULL
  ) THEN
    RETURN;
  END IF;

  PERFORM private.attribute_transfer_legs_to_accounting();

  SELECT count(*) INTO v_remaining
  FROM public.transactions
  WHERE transaction_kind = 'transfer'
    AND (
      created_by IS DISTINCT FROM private.accounting_system_user_id()
      OR (approval_status = 'approved'
          AND approved_by IS DISTINCT FROM private.accounting_system_user_id())
    );
  IF v_remaining > 0 THEN
    RAISE EXCEPTION 'Issue #71: % transfer leg(s) were not attributed to the accounting system user', v_remaining;
  END IF;
END;
$backfill$;

COMMIT;
