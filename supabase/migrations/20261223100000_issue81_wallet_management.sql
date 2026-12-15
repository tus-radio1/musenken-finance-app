-- Issue #81: wallet (財布) management by admins.
--
-- public.financial_accounts is the wallet master table. This migration makes
-- the rules of the admin management screen part of the database, so a direct
-- Data API call cannot break them:
--
--   * Name: trimmed, 1-50 characters (CHECK). UNIQUE already exists.
--   * INSERT (API roles): the row is appended at the end of the display order
--     (display_order = MAX + 10, serialized by an advisory lock) and starts
--     active. The "default cash wallet" (the active cash wallet with the lowest
--     display_order, id) therefore never changes by adding a wallet.
--   * UPDATE (API roles): id, type, display_order and created_at are immutable;
--     updated_at is maintained. Deactivation (is_active true -> false) is
--     refused when it would leave no active cash wallet, and when the wallet's
--     balance is not 0 (same definition as public.get_wallet_balances with no
--     cut-off). Reactivation and rename are unrestricted for admins.
--   * DELETE (API roles): refused. Wallets are deactivated, never removed.
--
-- The guards apply only when current_user is authenticated or anon, like
-- guard_transactions_write: the SQL editor, migrations and service paths keep
-- their escape hatch. RLS is unchanged (admin-only writes, active-member reads).
-- Every change already lands in audit_logs through the existing
-- audit_row_change trigger on this table.
--
-- Exceptions (SQLSTATE 23514, matched by message in the app):
--   'financial_accounts: last active cash wallet'
--   'financial_accounts: nonzero balance'
--   'financial_accounts: immutable column'
--   'financial_accounts: delete not allowed'
--
-- Additive: no data is rewritten. The name CHECK validates existing rows and
-- fails the migration if a stored name has surrounding spaces or exceeds 50
-- characters.
--
-- Rollback (roll forward preferred):
--   DROP TRIGGER guard_financial_accounts_write ON public.financial_accounts;
--   DROP FUNCTION private.guard_financial_accounts_write();
--   DROP FUNCTION private.financial_account_balance(uuid);
--   ALTER TABLE public.financial_accounts DROP CONSTRAINT financial_accounts_name_check;

BEGIN;

-- ---------------------------------------------------------------------------
-- 1. Name constraint
-- ---------------------------------------------------------------------------

ALTER TABLE public.financial_accounts
  ADD CONSTRAINT financial_accounts_name_check
  CHECK (name = btrim(name) AND char_length(name) BETWEEN 1 AND 50);

-- ---------------------------------------------------------------------------
-- 2. Balance helper
-- ---------------------------------------------------------------------------
-- SECURITY DEFINER so RLS on transactions cannot hide rows from the guard.
-- Same row set as get_wallet_balances with p_fiscal_year_id IS NULL. Admin
-- only, so it is not a balance oracle for other callers.

CREATE OR REPLACE FUNCTION private.financial_account_balance(p_wallet_id uuid)
RETURNS bigint
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  IF NOT COALESCE(public.is_admin(), false) THEN
    RAISE EXCEPTION 'Admin permission required' USING ERRCODE = '42501';
  END IF;

  RETURN (
    SELECT COALESCE(pg_catalog.sum(t.amount), 0)::bigint
    FROM public.transactions AS t
    WHERE t.financial_account_id = p_wallet_id
      AND t.deleted_at IS NULL
      AND t.approval_status IN ('accepted', 'approved', 'receipt_received', 'refunded', 'received')
  );
END;
$function$;

COMMENT ON FUNCTION private.financial_account_balance(uuid) IS
  'Issue #81: balance of one wallet over every group and fiscal year (accepted/approved/receipt_received/refunded/received, non-deleted rows). Admin only; used by guard_financial_accounts_write.';

ALTER FUNCTION private.financial_account_balance(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.financial_account_balance(uuid) FROM PUBLIC, anon, authenticated, service_role;
-- The guard trigger runs as the writing role (SECURITY INVOKER).
GRANT EXECUTE ON FUNCTION private.financial_account_balance(uuid) TO authenticated;
GRANT USAGE ON SCHEMA private TO authenticated, anon;

-- ---------------------------------------------------------------------------
-- 3. Write guard
-- ---------------------------------------------------------------------------
-- SECURITY INVOKER on purpose: current_user must be the caller. Callers that
-- are not admins are not guarded here; RLS refuses their writes (INSERT
-- WITH CHECK runs after this BEFORE trigger, UPDATE/DELETE never reach it).
--
-- Concurrency: inserts take an advisory transaction lock around the MAX() read.
-- A cash deactivation takes a second advisory transaction lock before counting
-- the other active cash wallets. Two simultaneous deactivations of the last
-- two cash wallets therefore serialize: the second waits for the first to
-- commit, then (READ COMMITTED takes a fresh snapshot per statement) sees it
-- inactive and is refused. Row locks on the other wallets are not taken, so
-- the two updates cannot deadlock on each other's rows. A transaction that books to a wallet
-- takes FOR SHARE on the wallet row (transaction_wallet_guard_state), so it
-- either commits before the balance is read or sees the wallet as inactive.

CREATE OR REPLACE FUNCTION private.guard_financial_accounts_write()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
  v_other_active_cash integer;
BEGIN
  IF current_user NOT IN ('authenticated', 'anon') THEN
    IF TG_OP = 'DELETE' THEN
      RETURN OLD;
    END IF;
    RETURN NEW;
  END IF;

  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'financial_accounts: delete not allowed' USING ERRCODE = '23514';
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF NOT COALESCE(public.is_admin(), false) THEN
      RETURN NEW;
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
      pg_catalog.hashtextextended('public.financial_accounts.display_order', 0)
    );
    SELECT COALESCE(pg_catalog.max(fa.display_order), 0) + 10
    INTO NEW.display_order
    FROM public.financial_accounts AS fa;
    NEW.is_active := true;
    NEW.created_at := pg_catalog.now();
    NEW.updated_at := NEW.created_at;
    RETURN NEW;
  END IF;

  -- UPDATE
  IF NEW.id IS DISTINCT FROM OLD.id
     OR NEW.type IS DISTINCT FROM OLD.type
     OR NEW.display_order IS DISTINCT FROM OLD.display_order
     OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
    RAISE EXCEPTION 'financial_accounts: immutable column' USING ERRCODE = '23514';
  END IF;

  NEW.updated_at := pg_catalog.now();

  IF OLD.is_active AND NOT NEW.is_active THEN
    IF OLD.type = 'cash' THEN
      PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended('public.financial_accounts.cash_deactivation', 0)
      );
      SELECT pg_catalog.count(*) INTO v_other_active_cash
      FROM public.financial_accounts AS fa
      WHERE fa.type = 'cash' AND fa.is_active AND fa.id <> OLD.id;
      IF v_other_active_cash = 0 THEN
        RAISE EXCEPTION 'financial_accounts: last active cash wallet' USING ERRCODE = '23514';
      END IF;
    END IF;

    IF private.financial_account_balance(OLD.id) <> 0 THEN
      RAISE EXCEPTION 'financial_accounts: nonzero balance' USING ERRCODE = '23514';
    END IF;
  END IF;

  RETURN NEW;
END;
$function$;

ALTER FUNCTION private.guard_financial_accounts_write() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.guard_financial_accounts_write() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER guard_financial_accounts_write
  BEFORE INSERT OR UPDATE OR DELETE ON public.financial_accounts
  FOR EACH ROW EXECUTE FUNCTION private.guard_financial_accounts_write();

COMMIT;
