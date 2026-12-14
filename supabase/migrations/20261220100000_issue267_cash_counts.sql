-- Issue #267: cash-box (金庫) denomination counts.
--
-- Admin and 会計 record dated counts of the bills and coins in the club's cash
-- box, including foreign currency, and compare each count's JPY total with the
-- ledger's cash-wallet balance as of that date.
--
--   * public.cash_counts: one row per dated count. JPY denominations are
--     integer columns; foreign currency rows live in a validated jsonb array
--     and are never part of the JPY total.
--   * RLS: every operation requires public.is_accounting_or_admin() (admin or
--     会計, active, not Tier 7, not password-change-pending).
--   * Audit: private.audit_row_change() is attached, so every insert, update
--     and delete lands in public.audit_logs. The function is re-created from
--     20261218100000 with only the table whitelist extended by 'cash_counts'.
--   * public.get_cash_balances_as_of(date[]): ledger balance of the cash
--     wallet(s) per date, used for the "difference" column on the list page.
--
-- Additive only: no existing table or data is rewritten, so the migration is
-- safe to deploy before or after the app.
--
-- Rollback (roll forward preferred):
--   DROP FUNCTION public.get_cash_balances_as_of(date[]);
--   DROP TABLE public.cash_counts;
--   DROP FUNCTION private.guard_cash_counts_write();
--   DROP FUNCTION public.is_valid_cash_foreign_items(jsonb);
--   and re-run the private.audit_row_change() body from
--   20261218100000_issue72_admin_self_row_break_glass_marker.sql.

BEGIN;

-- ---------------------------------------------------------------------------
-- 1. Validator for foreign_items
-- ---------------------------------------------------------------------------
-- An array (max 50 elements) of objects with exactly the keys currency,
-- denomination and quantity:
--   currency      string matching ^[A-Z]{3}$ (the selectable list lives in the app)
--   denomination  number, > 0, at most 2 decimal places, < 1e9
--   quantity      integer, 1..100000

CREATE OR REPLACE FUNCTION public.is_valid_cash_foreign_items(p_items jsonb)
RETURNS boolean
LANGUAGE plpgsql IMMUTABLE SET search_path = ''
AS $function$
DECLARE
  v_item jsonb;
  v_denomination numeric;
  v_quantity numeric;
BEGIN
  IF p_items IS NULL
     OR pg_catalog.jsonb_typeof(p_items) <> 'array'
     OR pg_catalog.jsonb_array_length(p_items) > 50 THEN
    RETURN false;
  END IF;

  FOR v_item IN SELECT e.value FROM pg_catalog.jsonb_array_elements(p_items) AS e(value) LOOP
    IF pg_catalog.jsonb_typeof(v_item) <> 'object'
       OR (SELECT pg_catalog.count(*) FROM pg_catalog.jsonb_object_keys(v_item)) <> 3
       OR NOT (v_item ? 'currency' AND v_item ? 'denomination' AND v_item ? 'quantity') THEN
      RETURN false;
    END IF;

    IF pg_catalog.jsonb_typeof(v_item -> 'currency') <> 'string'
       OR (v_item ->> 'currency') !~ '^[A-Z]{3}$' THEN
      RETURN false;
    END IF;

    IF pg_catalog.jsonb_typeof(v_item -> 'denomination') <> 'number'
       OR pg_catalog.jsonb_typeof(v_item -> 'quantity') <> 'number' THEN
      RETURN false;
    END IF;

    v_denomination := (v_item ->> 'denomination')::numeric;
    IF v_denomination <= 0
       OR v_denomination >= 1000000000
       OR v_denomination <> pg_catalog.round(v_denomination, 2) THEN
      RETURN false;
    END IF;

    v_quantity := (v_item ->> 'quantity')::numeric;
    IF v_quantity < 1
       OR v_quantity > 100000
       OR v_quantity <> pg_catalog.trunc(v_quantity) THEN
      RETURN false;
    END IF;
  END LOOP;

  RETURN true;
END;
$function$;

COMMENT ON FUNCTION public.is_valid_cash_foreign_items(jsonb) IS
  'Issue #267: validates cash_counts.foreign_items (array of at most 50 {currency, denomination, quantity} objects).';

ALTER FUNCTION public.is_valid_cash_foreign_items(jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.is_valid_cash_foreign_items(jsonb) FROM PUBLIC, anon, authenticated, service_role;
-- A CHECK constraint evaluates the function as the writing role.
GRANT EXECUTE ON FUNCTION public.is_valid_cash_foreign_items(jsonb) TO authenticated;

-- ---------------------------------------------------------------------------
-- 2. Table
-- ---------------------------------------------------------------------------

CREATE TABLE public.cash_counts (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  counted_on    date NOT NULL,
  yen_10000     integer NOT NULL DEFAULT 0 CONSTRAINT cash_counts_yen_10000_check CHECK (yen_10000 >= 0 AND yen_10000 <= 100000),
  yen_5000      integer NOT NULL DEFAULT 0 CONSTRAINT cash_counts_yen_5000_check CHECK (yen_5000 >= 0 AND yen_5000 <= 100000),
  yen_2000      integer NOT NULL DEFAULT 0 CONSTRAINT cash_counts_yen_2000_check CHECK (yen_2000 >= 0 AND yen_2000 <= 100000),
  yen_1000      integer NOT NULL DEFAULT 0 CONSTRAINT cash_counts_yen_1000_check CHECK (yen_1000 >= 0 AND yen_1000 <= 100000),
  yen_500       integer NOT NULL DEFAULT 0 CONSTRAINT cash_counts_yen_500_check CHECK (yen_500 >= 0 AND yen_500 <= 100000),
  yen_100       integer NOT NULL DEFAULT 0 CONSTRAINT cash_counts_yen_100_check CHECK (yen_100 >= 0 AND yen_100 <= 100000),
  yen_50        integer NOT NULL DEFAULT 0 CONSTRAINT cash_counts_yen_50_check CHECK (yen_50 >= 0 AND yen_50 <= 100000),
  yen_10        integer NOT NULL DEFAULT 0 CONSTRAINT cash_counts_yen_10_check CHECK (yen_10 >= 0 AND yen_10 <= 100000),
  yen_5         integer NOT NULL DEFAULT 0 CONSTRAINT cash_counts_yen_5_check CHECK (yen_5 >= 0 AND yen_5 <= 100000),
  yen_1         integer NOT NULL DEFAULT 0 CONSTRAINT cash_counts_yen_1_check CHECK (yen_1 >= 0 AND yen_1 <= 100000),
  foreign_items jsonb NOT NULL DEFAULT '[]'::jsonb
    CONSTRAINT cash_counts_foreign_items_check CHECK (public.is_valid_cash_foreign_items(foreign_items)),
  note          text
    CONSTRAINT cash_counts_note_check CHECK (note IS NULL OR char_length(note) <= 500),
  created_by    uuid NOT NULL DEFAULT auth.uid() REFERENCES public.profiles(id),
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_by    uuid REFERENCES public.profiles(id),
  updated_at    timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX cash_counts_counted_on_idx
  ON public.cash_counts (counted_on DESC, created_at DESC);

COMMENT ON TABLE public.cash_counts IS
  'Issue #267: dated counts of the bills and coins in the club cash box. Foreign currency lives in foreign_items and is never part of the JPY total. Admin and 会計 only.';

-- ---------------------------------------------------------------------------
-- 3. Writer-column guard
-- ---------------------------------------------------------------------------
-- INSERT: an authenticated caller cannot forge created_by; a new row has no
--         editor yet. Trusted paths without a JWT (migration owner, fixtures)
--         keep whatever they supply.
-- UPDATE: id, created_by and created_at are immutable; updated_at / updated_by
--         record the editor. An update that changes nothing else keeps the old
--         editor fields so it does not produce an audit row.

CREATE OR REPLACE FUNCTION private.guard_cash_counts_write()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF auth.uid() IS NOT NULL THEN
      NEW.created_by := auth.uid();
      NEW.created_at := pg_catalog.now();
    END IF;
    NEW.updated_by := NULL;
    NEW.updated_at := NEW.created_at;
    RETURN NEW;
  END IF;

  NEW.id := OLD.id;
  NEW.created_by := OLD.created_by;
  NEW.created_at := OLD.created_at;

  IF (pg_catalog.to_jsonb(NEW) - 'updated_at' - 'updated_by')
     = (pg_catalog.to_jsonb(OLD) - 'updated_at' - 'updated_by') THEN
    NEW.updated_at := OLD.updated_at;
    NEW.updated_by := OLD.updated_by;
    RETURN NEW;
  END IF;

  NEW.updated_at := pg_catalog.now();
  NEW.updated_by := auth.uid();
  RETURN NEW;
END;
$function$;

ALTER FUNCTION private.guard_cash_counts_write() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.guard_cash_counts_write() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER guard_cash_counts_write
  BEFORE INSERT OR UPDATE ON public.cash_counts
  FOR EACH ROW EXECUTE FUNCTION private.guard_cash_counts_write();

-- ---------------------------------------------------------------------------
-- 4. Privileges and RLS
-- ---------------------------------------------------------------------------

REVOKE ALL ON TABLE public.cash_counts FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.cash_counts TO authenticated;
ALTER TABLE public.cash_counts ENABLE ROW LEVEL SECURITY;

CREATE POLICY cash_counts_select_accounting_admin ON public.cash_counts
  FOR SELECT TO authenticated
  USING ((SELECT public.is_accounting_or_admin()));
CREATE POLICY cash_counts_insert_accounting_admin ON public.cash_counts
  FOR INSERT TO authenticated
  WITH CHECK ((SELECT public.is_accounting_or_admin()));
CREATE POLICY cash_counts_update_accounting_admin ON public.cash_counts
  FOR UPDATE TO authenticated
  USING ((SELECT public.is_accounting_or_admin()))
  WITH CHECK ((SELECT public.is_accounting_or_admin()));
CREATE POLICY cash_counts_delete_accounting_admin ON public.cash_counts
  FOR DELETE TO authenticated
  USING ((SELECT public.is_accounting_or_admin()));
CREATE POLICY temp_password_gate_cash_counts ON public.cash_counts
  AS RESTRICTIVE FOR ALL TO authenticated
  USING (NOT (SELECT public.password_change_pending()))
  WITH CHECK (NOT (SELECT public.password_change_pending()));

-- ---------------------------------------------------------------------------
-- 5. Audit: private.audit_row_change() from 20261218100000 with only the
--    table whitelist extended by 'cash_counts' (the key name stays 'id').
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION private.audit_row_change()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_old jsonb;
  v_new jsonb;
  v_old_snapshot jsonb;
  v_new_snapshot jsonb;
  v_key_name text;
  v_record_id text;
  v_changed_columns jsonb;
  v_action text;
  v_actor uuid;
  v_actor_kind text;
  v_actor_label text;
BEGIN
  IF TG_TABLE_SCHEMA <> 'public'
     OR TG_TABLE_NAME NOT IN (
       'transactions', 'subsidy_items', 'budgets', 'user_roles', 'profiles',
       'financial_accounts', 'accounting_groups', 'fiscal_years', 'roles', 'system_config',
       'subsidy_item_links', 'cash_counts'
     ) THEN
    RAISE EXCEPTION 'Unsupported audit trigger attachment';
  END IF;

  v_key_name := CASE TG_TABLE_NAME
    WHEN 'fiscal_years' THEN 'year'
    WHEN 'system_config' THEN 'key'
    ELSE 'id'
  END;

  IF TG_OP = 'INSERT' THEN
    v_new := pg_catalog.to_jsonb(NEW);
    v_old_snapshot := NULL;
    v_new_snapshot := v_new;
    v_action := 'INSERT';
    v_record_id := v_new ->> v_key_name;
  ELSIF TG_OP = 'DELETE' THEN
    v_old := pg_catalog.to_jsonb(OLD);
    v_old_snapshot := v_old;
    v_new_snapshot := NULL;
    v_action := 'DELETE';
    v_record_id := v_old ->> v_key_name;
  ELSE
    v_old := pg_catalog.to_jsonb(OLD);
    v_new := pg_catalog.to_jsonb(NEW);
    IF (v_old - 'updated_at') = (v_new - 'updated_at') THEN
      RETURN NEW;
    END IF;
    IF v_old ->> 'deleted_at' IS NULL AND v_new ->> 'deleted_at' IS NOT NULL THEN
      v_action := 'SOFT_DELETE';
    ELSE
      v_action := 'UPDATE';
    END IF;
    v_old_snapshot := v_old;
    v_new_snapshot := v_new;
    v_record_id := v_new ->> v_key_name;
  END IF;

  IF v_record_id IS NULL THEN
    RAISE EXCEPTION 'Audit key % is missing for %.%', v_key_name, TG_TABLE_SCHEMA, TG_TABLE_NAME;
  END IF;

  IF TG_TABLE_NAME = 'fiscal_years'
     AND session_user = 'postgres'
     AND auth.role() IS NULL AND auth.uid() IS NULL
     AND EXISTS (
       SELECT 1
       FROM private.audit_system_context AS context
       WHERE context.transaction_id = pg_catalog.txid_current()
         AND context.label = 'update-fiscal-year'
     ) THEN
    v_actor := NULL;
    v_actor_kind := 'system';
    v_actor_label := 'update-fiscal-year';
  ELSIF auth.role() = 'service_role' THEN
    v_actor := NULL;
    v_actor_kind := 'service';
    v_actor_label := NULL;
  ELSIF auth.uid() IS NOT NULL THEN
    v_actor := auth.uid();
    v_actor_kind := 'user';
    v_actor_label := NULL;
  ELSE
    v_actor := NULL;
    v_actor_kind := 'unknown';
    v_actor_label := NULL;
  END IF;

  IF TG_TABLE_NAME = 'profiles' THEN
    IF TG_OP = 'INSERT' THEN
      SELECT COALESCE(pg_catalog.jsonb_agg(column_name ORDER BY column_name), '[]'::jsonb)
      INTO v_changed_columns
      FROM pg_catalog.jsonb_object_keys(v_new - 'id' - 'name' - 'grade' - 'deleted_at' - 'updated_at') AS keys(column_name);
    ELSIF TG_OP = 'DELETE' THEN
      SELECT COALESCE(pg_catalog.jsonb_agg(column_name ORDER BY column_name), '[]'::jsonb)
      INTO v_changed_columns
      FROM pg_catalog.jsonb_object_keys(v_old - 'id' - 'name' - 'grade' - 'deleted_at' - 'updated_at') AS keys(column_name);
    ELSE
      SELECT COALESCE(pg_catalog.jsonb_agg(column_name ORDER BY column_name), '[]'::jsonb)
      INTO v_changed_columns
      FROM (
        SELECT candidates.column_name
        FROM (
          SELECT column_name
          FROM pg_catalog.jsonb_object_keys(v_old - 'id' - 'name' - 'grade' - 'deleted_at' - 'updated_at') AS old_keys(column_name)
          UNION
          SELECT column_name
          FROM pg_catalog.jsonb_object_keys(v_new - 'id' - 'name' - 'grade' - 'deleted_at' - 'updated_at') AS new_keys(column_name)
        ) AS candidates
        WHERE (v_old -> candidates.column_name) IS DISTINCT FROM (v_new -> candidates.column_name)
      ) AS changed;
    END IF;

    IF v_old_snapshot IS NOT NULL THEN
      v_old_snapshot := pg_catalog.jsonb_build_object(
        'id', v_old -> 'id',
        'name', v_old -> 'name',
        'grade', v_old -> 'grade',
        'deleted_at', v_old -> 'deleted_at',
        'changed_columns', v_changed_columns
      );
    END IF;
    IF v_new_snapshot IS NOT NULL THEN
      v_new_snapshot := pg_catalog.jsonb_build_object(
        'id', v_new -> 'id',
        'name', v_new -> 'name',
        'grade', v_new -> 'grade',
        'deleted_at', v_new -> 'deleted_at',
        'changed_columns', v_changed_columns
      );
    END IF;
  END IF;

  IF TG_TABLE_NAME = 'transactions'
     AND v_actor_kind = 'user'
     AND public.is_admin()
     AND (
       -- (A) approval fields changed on a row the admin owns before or after the change
       (TG_OP = 'UPDATE'
        AND auth.uid() IN ((v_old ->> 'created_by')::uuid, (v_new ->> 'created_by')::uuid)
        AND ROW(v_old -> 'approval_status', v_old -> 'approved_by', v_old -> 'approved_at', v_old -> 'rejected_reason')
          IS DISTINCT FROM ROW(v_new -> 'approval_status', v_new -> 'approved_by', v_new -> 'approved_at', v_new -> 'rejected_reason'))
       -- (B) the admin takes over a row that already carries a decision
       OR (TG_OP = 'UPDATE'
        AND (v_new ->> 'created_by')::uuid = auth.uid()
        AND (v_old ->> 'created_by') IS DISTINCT FROM (v_new ->> 'created_by')
        AND v_new ->> 'approval_status' IS DISTINCT FROM 'pending')
       -- (C) the admin inserts their own row in a decided state (Data API bypass of createTransaction)
       OR (TG_OP = 'INSERT'
        AND (v_new ->> 'created_by')::uuid = auth.uid()
        AND v_new ->> 'transaction_kind' IS DISTINCT FROM 'transfer'
        AND ROW(v_new ->> 'approval_status', v_new ->> 'approved_by', v_new ->> 'approved_at', v_new ->> 'rejected_reason')
          IS DISTINCT FROM ROW('pending'::text, NULL::text, NULL::text, NULL::text))
     ) THEN
    v_new_snapshot := pg_catalog.jsonb_set(
      v_new_snapshot,
      '{break_glass}',
      '"admin_self_row_correction"'::jsonb,
      true
    );
  END IF;

  INSERT INTO public.audit_logs (
    table_name, record_id, action, old_data, new_data, changed_by,
    source, actor_kind, actor_label, operation_id
  ) VALUES (
    TG_TABLE_NAME, v_record_id, v_action, v_old_snapshot, v_new_snapshot, v_actor,
    'db_trigger', v_actor_kind, v_actor_label, NULL
  );

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$function$;

ALTER FUNCTION private.audit_row_change() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.audit_row_change() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER audit_row_change
  AFTER INSERT OR UPDATE OR DELETE ON public.cash_counts
  FOR EACH ROW EXECUTE FUNCTION private.audit_row_change();

-- ---------------------------------------------------------------------------
-- 6. Ledger balance of the cash wallet as of each date
-- ---------------------------------------------------------------------------
-- Same row set as get_wallet_balances (20261210120000): non-deleted rows in an
-- approved-onward status, here restricted to wallets of type 'cash' and to
-- t.date <= the requested date. SECURITY INVOKER keeps the caller's RLS; the
-- explicit check refuses everyone else with 42501 instead of a partial sum.

CREATE OR REPLACE FUNCTION public.get_cash_balances_as_of(p_dates date[])
RETURNS TABLE(as_of date, balance bigint)
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path = ''
AS $function$
BEGIN
  IF NOT COALESCE(public.is_accounting_or_admin(), false) THEN
    RAISE EXCEPTION 'Accounting or admin permission required' USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  SELECT d.as_of,
    COALESCE((
      SELECT SUM(t.amount)
      FROM public.transactions AS t
      JOIN public.financial_accounts AS fa ON fa.id = t.financial_account_id
      WHERE fa.type = 'cash'
        AND t.deleted_at IS NULL
        AND t.approval_status IN ('accepted', 'approved', 'receipt_received', 'refunded', 'received')
        AND t.date <= d.as_of
    ), 0)::bigint AS balance
  FROM (
    SELECT DISTINCT x.value AS as_of
    FROM pg_catalog.unnest(p_dates) AS x(value)
    WHERE x.value IS NOT NULL
  ) AS d
  ORDER BY d.as_of;
END;
$function$;

COMMENT ON FUNCTION public.get_cash_balances_as_of(date[]) IS
  'Issue #267: ledger balance of the cash wallet(s) (financial_accounts.type = cash) as of each given date (t.date <= date). '
  'Counts accepted/approved/receipt_received/refunded/received, non-deleted rows, transfers included. '
  'Admin and 会計 only.';

ALTER FUNCTION public.get_cash_balances_as_of(date[]) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_cash_balances_as_of(date[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_cash_balances_as_of(date[]) TO authenticated;

COMMIT;
