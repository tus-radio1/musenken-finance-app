-- Issue #90, PR4a: foundation for linking subsidy items to real ledger
-- transactions (Option A). Spec: .claude/docs/plans/subsidy-pr4-spec.md.
--
-- This release is compatible with the currently deployed application:
-- every existing item becomes 'legacy_virtual', the feature flag defaults to
-- 'false' (so Data API inserts stay legacy), no link can be written through
-- the Data API, and every new guard returns early when no link exists.

BEGIN;

-- ---------------------------------------------------------------------------
-- 3.1 subsidy_items columns
-- ---------------------------------------------------------------------------

-- A constant default backfills every existing row without a rewrite and
-- without firing row triggers.
ALTER TABLE public.subsidy_items
  ADD COLUMN ledger_mode text NOT NULL DEFAULT 'legacy_virtual'
    CONSTRAINT subsidy_items_ledger_mode_check
    CHECK (ledger_mode IN ('legacy_virtual', 'linked')),
  ADD COLUMN filing_locked boolean NOT NULL DEFAULT false;

DO $assert$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.subsidy_items AS si
    WHERE si.ledger_mode <> 'legacy_virtual' OR si.filing_locked
  ) THEN
    RAISE EXCEPTION 'subsidy_items backfill produced a non-legacy row';
  END IF;
END;
$assert$;

COMMENT ON COLUMN public.subsidy_items.ledger_mode IS
  'legacy_virtual: ledger shows virtual subsidy rows (pre-#90). linked: purchases and grants are real transactions linked through subsidy_item_links.';
COMMENT ON COLUMN public.subsidy_items.filing_locked IS
  'Set once the item is filed; never cleared. Freezes linked transactions.';

-- ---------------------------------------------------------------------------
-- 3.2 subsidy_item_links
-- ---------------------------------------------------------------------------

CREATE TABLE public.subsidy_item_links (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  subsidy_item_id   uuid NOT NULL REFERENCES public.subsidy_items(id) ON DELETE RESTRICT,
  transaction_id    uuid NOT NULL REFERENCES public.transactions(id) ON DELETE RESTRICT,
  role              text NOT NULL
    CONSTRAINT subsidy_item_links_role_check CHECK (role IN ('purchase', 'grant')),
  allocated_amount  integer NOT NULL
    CONSTRAINT subsidy_item_links_allocated_amount_check CHECK (allocated_amount > 0),
  actual_quantity   numeric(12, 3)
    CONSTRAINT subsidy_item_links_actual_quantity_check CHECK (actual_quantity IS NULL OR actual_quantity > 0),
  actual_unit_price integer
    CONSTRAINT subsidy_item_links_actual_unit_price_check CHECK (actual_unit_price IS NULL OR actual_unit_price >= 0),
  purchase_note     text
    CONSTRAINT subsidy_item_links_purchase_note_check CHECK (purchase_note IS NULL OR char_length(purchase_note) <= 500),
  created_by        uuid NOT NULL REFERENCES public.profiles(id),
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT subsidy_item_links_item_transaction_key UNIQUE (subsidy_item_id, transaction_id),
  CONSTRAINT subsidy_item_links_grant_fields_check CHECK (
    role = 'purchase'
    OR (actual_quantity IS NULL AND actual_unit_price IS NULL AND purchase_note IS NULL)
  )
);
-- (subsidy_item_id, ...) lookups use the UNIQUE index.
CREATE INDEX subsidy_item_links_transaction_id_idx
  ON public.subsidy_item_links (transaction_id);
COMMENT ON TABLE public.subsidy_item_links IS
  'Breakdown of a real transaction across subsidy items. Never an extra ledger row. Written only by SECURITY DEFINER RPCs.';

-- ---------------------------------------------------------------------------
-- 3.4 Privileges
-- ---------------------------------------------------------------------------

REVOKE ALL ON TABLE public.subsidy_item_links FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.subsidy_item_links TO authenticated;
ALTER TABLE public.subsidy_item_links ENABLE ROW LEVEL SECURITY;

-- ---------------------------------------------------------------------------
-- 4.1 Policies: a link is readable exactly when the caller can read its
-- transaction or its item through their own RLS. No write policy exists.
-- ---------------------------------------------------------------------------

CREATE POLICY subsidy_item_links_select_visible ON public.subsidy_item_links
  FOR SELECT TO authenticated
  USING (
    EXISTS (SELECT 1 FROM public.transactions AS t WHERE t.id = subsidy_item_links.transaction_id)
    OR EXISTS (SELECT 1 FROM public.subsidy_items AS si WHERE si.id = subsidy_item_links.subsidy_item_id)
  );
CREATE POLICY visibility_subsidy_item_links_select ON public.subsidy_item_links
  AS RESTRICTIVE FOR SELECT TO authenticated
  USING ((SELECT auth.uid()) IS NOT NULL);
CREATE POLICY temp_password_gate_subsidy_item_links ON public.subsidy_item_links
  AS RESTRICTIVE FOR ALL TO authenticated
  USING (NOT (SELECT public.password_change_pending()))
  WITH CHECK (NOT (SELECT public.password_change_pending()));

-- ---------------------------------------------------------------------------
-- 4.2 Audit: the latest private.audit_row_change() body (live definition
-- after 20261204150000) with 'subsidy_item_links' added to the allowlist.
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
       'subsidy_item_links'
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
     AND TG_OP = 'UPDATE'
     AND v_actor_kind = 'user'
     AND public.is_admin()
     AND (v_old ->> 'created_by')::uuid = auth.uid()
     AND ROW(v_old -> 'approval_status', v_old -> 'approved_by', v_old -> 'approved_at', v_old -> 'rejected_reason')
       IS DISTINCT FROM ROW(v_new -> 'approval_status', v_new -> 'approved_by', v_new -> 'approved_at', v_new -> 'rejected_reason') THEN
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
  AFTER INSERT OR UPDATE OR DELETE ON public.subsidy_item_links
  FOR EACH ROW EXECUTE FUNCTION private.audit_row_change();

-- ---------------------------------------------------------------------------
-- 3.3 Feature flag (audited by the existing system_config row trigger)
-- ---------------------------------------------------------------------------

INSERT INTO public.system_config (key, value, description)
VALUES ('subsidy_linked_ledger_enabled', 'false',
        'When true, new subsidy items use the linked ledger model (#90). Keep false until PR2, PR5, PR6 and PR7 are released.')
ON CONFLICT (key) DO NOTHING;

-- ---------------------------------------------------------------------------
-- Private guard helpers. They bypass RLS for the guards only and return
-- booleans, never row data.
-- ---------------------------------------------------------------------------

-- True only when the flag value is exactly 'true'. A missing row or any other
-- text is false (fail closed).
CREATE OR REPLACE FUNCTION private.subsidy_linked_ledger_enabled()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT COALESCE((
    SELECT sc.value = 'true'
    FROM public.system_config AS sc
    WHERE sc.key = 'subsidy_linked_ledger_enabled'
  ), false);
$$;

CREATE OR REPLACE FUNCTION private.subsidy_item_has_links(p_item_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.subsidy_item_links AS l
    WHERE l.subsidy_item_id = p_item_id
  );
$$;

-- Needed by T1 regardless of the caller's visibility of the item.
CREATE OR REPLACE FUNCTION private.subsidy_item_is_linked(p_item_id uuid)
RETURNS boolean
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  RETURN EXISTS (
    SELECT 1 FROM public.subsidy_items AS si
    WHERE si.id = p_item_id AND si.ledger_mode = 'linked'
  );
END;
$$;

-- Link state of one transaction. Linked items are locked FOR SHARE in id
-- order so that a concurrent lock-setting RPC and a transaction edit
-- serialize. An item counts as locked once it is filed, paid, or has a
-- received grant on a live transaction.
CREATE OR REPLACE FUNCTION private.transaction_subsidy_link_state(p_transaction_id uuid)
RETURNS TABLE (has_links boolean, has_grant boolean, any_item_locked boolean)
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_link_count bigint;
  v_has_grant boolean;
  v_locked boolean;
BEGIN
  SELECT count(*), COALESCE(bool_or(l.role = 'grant'), false)
  INTO v_link_count, v_has_grant
  FROM public.subsidy_item_links AS l
  WHERE l.transaction_id = p_transaction_id;

  IF v_link_count = 0 THEN
    RETURN QUERY SELECT false, false, false;
    RETURN;
  END IF;

  PERFORM 1
  FROM public.subsidy_items AS si
  WHERE si.id IN (
    SELECT l.subsidy_item_id FROM public.subsidy_item_links AS l
    WHERE l.transaction_id = p_transaction_id
  )
  ORDER BY si.id
  FOR SHARE;

  SELECT EXISTS (
    SELECT 1
    FROM public.subsidy_items AS si
    WHERE si.id IN (
        SELECT l.subsidy_item_id FROM public.subsidy_item_links AS l
        WHERE l.transaction_id = p_transaction_id
      )
      AND (
        si.filing_locked
        OR si.status = 'paid'
        OR EXISTS (
          SELECT 1
          FROM public.subsidy_item_links AS gl
          JOIN public.transactions AS gt ON gt.id = gl.transaction_id
          WHERE gl.subsidy_item_id = si.id
            AND gl.role = 'grant'
            AND gt.deleted_at IS NULL
            AND gt.approval_status = 'received'
        )
      )
  ) INTO v_locked;

  RETURN QUERY SELECT true, v_has_grant, v_locked;
END;
$$;

ALTER FUNCTION private.subsidy_linked_ledger_enabled() OWNER TO postgres;
ALTER FUNCTION private.subsidy_item_has_links(uuid) OWNER TO postgres;
ALTER FUNCTION private.subsidy_item_is_linked(uuid) OWNER TO postgres;
ALTER FUNCTION private.transaction_subsidy_link_state(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.subsidy_linked_ledger_enabled() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.subsidy_item_has_links(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.subsidy_item_is_linked(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.transaction_subsidy_link_state(uuid) FROM PUBLIC, anon, authenticated, service_role;
-- The invoker guards below call these as the Data API role. USAGE on the
-- private schema was granted by 20261206140000. service_role is a trusted
-- caller bound by the every-caller rules (T1, T6, T7, S6), so it needs the
-- helpers those rules use; otherwise its writes to unlinked rows would fail.
GRANT USAGE ON SCHEMA private TO service_role;
GRANT EXECUTE ON FUNCTION private.subsidy_linked_ledger_enabled() TO authenticated;
GRANT EXECUTE ON FUNCTION private.subsidy_item_has_links(uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION private.subsidy_item_is_linked(uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION private.transaction_subsidy_link_state(uuid) TO authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 4.3 Guard on transactions. Independent of guard_transactions_write: both
-- only raise, so their order does not matter. Unlinked transactions return
-- at T2 with unchanged behaviour.
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.guard_transactions_subsidy_links()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  -- SECURITY INVOKER: trusted definer RPCs, migrations and service_role keep
  -- their own current_user.
  v_is_api boolean := current_user IN ('authenticated', 'anon');
  v_state record;
  v_core_changed boolean;
  v_approval_changed boolean;
BEGIN
  -- T1: the legacy FK must never point at a linked item.
  IF TG_OP = 'INSERT' THEN
    IF NEW.subsidy_item_id IS NOT NULL
      AND private.subsidy_item_is_linked(NEW.subsidy_item_id)
    THEN
      RAISE EXCEPTION 'transactions: legacy subsidy link not allowed for linked item'
        USING ERRCODE = '42501';
    END IF;
    -- T2: a new row has no links yet.
    RETURN NEW;
  END IF;

  IF TG_OP = 'UPDATE' THEN
    IF NEW.subsidy_item_id IS NOT NULL
      AND NEW.subsidy_item_id IS DISTINCT FROM OLD.subsidy_item_id
      AND private.subsidy_item_is_linked(NEW.subsidy_item_id)
    THEN
      RAISE EXCEPTION 'transactions: legacy subsidy link not allowed for linked item'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  -- T2: rows without links keep their existing behaviour.
  SELECT * INTO v_state FROM private.transaction_subsidy_link_state(OLD.id);
  IF v_state.has_links IS DISTINCT FROM true THEN
    IF TG_OP = 'DELETE' THEN
      RETURN OLD;
    END IF;
    RETURN NEW;
  END IF;

  IF TG_OP = 'DELETE' THEN
    -- T3: no Data API caller, 会計 and admin included, deletes a linked row.
    IF v_is_api THEN
      RAISE EXCEPTION 'transactions: linked subsidy transaction cannot be deleted'
        USING ERRCODE = '42501';
    END IF;
    -- T6
    IF v_state.any_item_locked THEN
      RAISE EXCEPTION 'transactions: linked subsidy transaction is locked'
        USING ERRCODE = '42501';
    END IF;
    RETURN OLD;
  END IF;

  v_core_changed :=
    ROW(NEW.amount, NEW.transaction_kind, NEW.accounting_group_id, NEW.fiscal_year_id,
        NEW.date, NEW.receipt_url, NEW.deleted_at, NEW.subsidy_item_id,
        NEW.transfer_id, NEW.created_by)
    IS DISTINCT FROM
    ROW(OLD.amount, OLD.transaction_kind, OLD.accounting_group_id, OLD.fiscal_year_id,
        OLD.date, OLD.receipt_url, OLD.deleted_at, OLD.subsidy_item_id,
        OLD.transfer_id, OLD.created_by);
  v_approval_changed :=
    ROW(NEW.approval_status, NEW.approved_by, NEW.approved_at, NEW.rejected_reason)
    IS DISTINCT FROM
    ROW(OLD.approval_status, OLD.approved_by, OLD.approved_at, OLD.rejected_reason);

  -- T4
  IF v_is_api AND v_core_changed THEN
    RAISE EXCEPTION 'transactions: linked subsidy transaction must be changed through its RPC'
      USING ERRCODE = '42501';
  END IF;

  -- T5: grant confirmation belongs to its RPC (PR7).
  IF v_is_api AND v_state.has_grant AND v_approval_changed THEN
    RAISE EXCEPTION 'transactions: linked subsidy grant must be confirmed through its RPC'
      USING ERRCODE = '42501';
  END IF;

  -- T6: binds trusted callers too.
  IF v_state.any_item_locked AND v_core_changed THEN
    RAISE EXCEPTION 'transactions: linked subsidy transaction is locked'
      USING ERRCODE = '42501';
  END IF;

  -- T7: after submission a purchase may still be reimbursed, nothing else.
  IF v_state.any_item_locked
    AND NOT v_state.has_grant
    AND NEW.approval_status IS DISTINCT FROM OLD.approval_status
    AND NOT (OLD.approval_status = 'approved' AND NEW.approval_status = 'refunded')
  THEN
    RAISE EXCEPTION 'transactions: linked subsidy transaction is locked'
      USING ERRCODE = '42501';
  END IF;

  -- T8
  RETURN NEW;
END;
$$;

ALTER FUNCTION public.guard_transactions_subsidy_links() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.guard_transactions_subsidy_links() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER guard_transactions_subsidy_links
  BEFORE INSERT OR UPDATE OR DELETE ON public.transactions
  FOR EACH ROW EXECUTE FUNCTION public.guard_transactions_subsidy_links();

-- ---------------------------------------------------------------------------
-- 4.4 Link invariants, checked at commit (deferred constraint triggers).
-- They bind trusted callers too; future RPCs rely on them.
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION private.assert_subsidy_link_invariants(p_transaction_id uuid)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_tx record;
  v_link_count bigint;
  v_role_count bigint;
  v_role text;
  v_allocated bigint;
BEGIN
  IF p_transaction_id IS NULL THEN
    RETURN;
  END IF;

  -- Serialize concurrent link writers on the same transaction. Each
  -- statement below then reads a fresh snapshot of the committed links.
  SELECT t.id, t.amount, t.transaction_kind, t.transfer_id,
    t.accounting_group_id, t.subsidy_item_id
  INTO v_tx
  FROM public.transactions AS t
  WHERE t.id = p_transaction_id
  FOR NO KEY UPDATE;

  SELECT count(*), count(DISTINCT l.role), min(l.role), COALESCE(sum(l.allocated_amount), 0)
  INTO v_link_count, v_role_count, v_role, v_allocated
  FROM public.subsidy_item_links AS l
  WHERE l.transaction_id = p_transaction_id;

  IF v_link_count = 0 THEN
    RETURN;
  END IF;

  IF v_tx.id IS NULL THEN
    RAISE EXCEPTION 'subsidy_item_links: linked transaction is missing'
      USING ERRCODE = '23514';
  END IF;

  -- Lock the linked items (transaction first, then items in id order, the
  -- same order as guard_transactions_subsidy_links) so that a concurrent
  -- mode, group or deletion change of an item cannot slip between this
  -- check and commit. The checks below run as new statements and therefore
  -- read the item rows as they are once the locks are granted.
  PERFORM 1
  FROM public.subsidy_items AS si
  WHERE si.id IN (
    SELECT l.subsidy_item_id FROM public.subsidy_item_links AS l
    WHERE l.transaction_id = p_transaction_id
  )
  ORDER BY si.id
  FOR SHARE;

  -- I1
  IF v_tx.transaction_kind = 'transfer' OR v_tx.transfer_id IS NOT NULL THEN
    RAISE EXCEPTION 'subsidy_item_links: transfers cannot be linked'
      USING ERRCODE = '23514';
  END IF;

  -- I2
  IF v_role_count <> 1 THEN
    RAISE EXCEPTION 'subsidy_item_links: one transaction carries one role'
      USING ERRCODE = '23514';
  END IF;
  IF (v_role = 'purchase' AND (v_tx.transaction_kind <> 'expense' OR v_tx.amount >= 0))
    OR (v_role = 'grant' AND (v_tx.transaction_kind <> 'income' OR v_tx.amount <= 0))
  THEN
    RAISE EXCEPTION 'subsidy_item_links: link role does not match the transaction'
      USING ERRCODE = '23514';
  END IF;

  -- I3
  IF (v_role = 'purchase' AND v_allocated > abs(v_tx.amount::bigint))
    OR (v_role = 'grant' AND v_allocated <> v_tx.amount::bigint)
  THEN
    RAISE EXCEPTION 'subsidy_item_links: allocations do not match the transaction amount'
      USING ERRCODE = '23514';
  END IF;

  -- I4
  IF EXISTS (
    SELECT 1
    FROM public.subsidy_item_links AS l
    JOIN public.subsidy_items AS si ON si.id = l.subsidy_item_id
    WHERE l.transaction_id = p_transaction_id
      AND si.accounting_group_id IS DISTINCT FROM v_tx.accounting_group_id
  ) THEN
    RAISE EXCEPTION 'subsidy_item_links: item and transaction groups differ'
      USING ERRCODE = '23514';
  END IF;

  -- I5
  IF v_tx.subsidy_item_id IS NOT NULL THEN
    RAISE EXCEPTION 'subsidy_item_links: linked transaction has a legacy subsidy reference'
      USING ERRCODE = '23514';
  END IF;

  -- I6
  IF EXISTS (
    SELECT 1
    FROM public.subsidy_item_links AS l
    JOIN public.subsidy_items AS si ON si.id = l.subsidy_item_id
    WHERE l.transaction_id = p_transaction_id
      AND si.ledger_mode IS DISTINCT FROM 'linked'
  ) THEN
    RAISE EXCEPTION 'subsidy_item_links: item is not in linked ledger mode'
      USING ERRCODE = '23514';
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION private.check_subsidy_item_link_row()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  -- Re-allocation to another item is delete + insert inside an RPC. The id
  -- is immutable too, so the INSERT check below always finds a live link.
  IF TG_OP = 'UPDATE' THEN
    IF ROW(NEW.id, NEW.subsidy_item_id, NEW.transaction_id, NEW.role, NEW.created_by)
      IS DISTINCT FROM
      ROW(OLD.id, OLD.subsidy_item_id, OLD.transaction_id, OLD.role, OLD.created_by)
    THEN
      RAISE EXCEPTION 'subsidy_item_links: link identity is immutable'
        USING ERRCODE = '23514';
    END IF;
  END IF;

  -- Transaction invariants first: they lock the transaction and then its
  -- linked items, which the item check below relies on.
  IF TG_OP = 'DELETE' THEN
    PERFORM private.assert_subsidy_link_invariants(OLD.transaction_id);
  ELSE
    PERFORM private.assert_subsidy_link_invariants(NEW.transaction_id);
  END IF;

  -- A new link must target a live linked item. A link that was inserted and
  -- removed again inside the same transaction no longer needs the check.
  IF TG_OP = 'INSERT' THEN
    IF EXISTS (SELECT 1 FROM public.subsidy_item_links AS l WHERE l.id = NEW.id)
      AND NOT EXISTS (
        SELECT 1 FROM public.subsidy_items AS si
        WHERE si.id = NEW.subsidy_item_id
          AND si.deleted_at IS NULL
          AND si.ledger_mode = 'linked'
      )
    THEN
      RAISE EXCEPTION 'subsidy_item_links: item must be live and in linked ledger mode'
        USING ERRCODE = '23514';
    END IF;
  END IF;

  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION private.check_transaction_subsidy_links()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  PERFORM private.assert_subsidy_link_invariants(NEW.id);
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION private.check_subsidy_item_links()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_transaction_id uuid;
BEGIN
  FOR v_transaction_id IN
    SELECT DISTINCT l.transaction_id
    FROM public.subsidy_item_links AS l
    WHERE l.subsidy_item_id = NEW.id
    ORDER BY l.transaction_id
  LOOP
    PERFORM private.assert_subsidy_link_invariants(v_transaction_id);
  END LOOP;
  RETURN NULL;
END;
$$;

ALTER FUNCTION private.assert_subsidy_link_invariants(uuid) OWNER TO postgres;
ALTER FUNCTION private.check_subsidy_item_link_row() OWNER TO postgres;
ALTER FUNCTION private.check_transaction_subsidy_links() OWNER TO postgres;
ALTER FUNCTION private.check_subsidy_item_links() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.assert_subsidy_link_invariants(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.check_subsidy_item_link_row() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.check_transaction_subsidy_links() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.check_subsidy_item_links() FROM PUBLIC, anon, authenticated, service_role;

CREATE CONSTRAINT TRIGGER subsidy_item_links_invariants
  AFTER INSERT OR UPDATE OR DELETE ON public.subsidy_item_links
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
  EXECUTE FUNCTION private.check_subsidy_item_link_row();

CREATE CONSTRAINT TRIGGER transactions_subsidy_link_invariants
  AFTER UPDATE ON public.transactions
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
  WHEN (OLD.amount IS DISTINCT FROM NEW.amount
     OR OLD.transaction_kind IS DISTINCT FROM NEW.transaction_kind
     OR OLD.accounting_group_id IS DISTINCT FROM NEW.accounting_group_id
     OR OLD.subsidy_item_id IS DISTINCT FROM NEW.subsidy_item_id
     OR OLD.transfer_id IS DISTINCT FROM NEW.transfer_id)
  EXECUTE FUNCTION private.check_transaction_subsidy_links();

CREATE CONSTRAINT TRIGGER subsidy_items_link_invariants
  AFTER UPDATE ON public.subsidy_items
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
  WHEN (OLD.accounting_group_id IS DISTINCT FROM NEW.accounting_group_id
     OR OLD.ledger_mode IS DISTINCT FROM NEW.ledger_mode)
  EXECUTE FUNCTION private.check_subsidy_item_links();

-- ---------------------------------------------------------------------------
-- 4.5 Guard on subsidy_items. A separate trigger so that
-- guard_subsidy_items_write (#84) is not redefined.
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.guard_subsidy_items_ledger_mode()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_is_api boolean := current_user IN ('authenticated', 'anon');
BEGIN
  IF TG_OP = 'INSERT' THEN
    -- S1: the flag decides the mode of Data API inserts; the client value
    -- is ignored. S2: trusted inserts keep the given values.
    IF v_is_api THEN
      IF NEW.filing_locked IS DISTINCT FROM false THEN
        RAISE EXCEPTION 'subsidy_items: filing lock cannot be set on insert'
          USING ERRCODE = '42501';
      END IF;
      NEW.ledger_mode := CASE
        WHEN private.subsidy_linked_ledger_enabled() THEN 'linked'
        ELSE 'legacy_virtual'
      END;
    END IF;
    RETURN NEW;
  END IF;

  -- S3: mode and lock are managed by trusted RPCs only.
  IF v_is_api
    AND ROW(NEW.ledger_mode, NEW.filing_locked)
      IS DISTINCT FROM ROW(OLD.ledger_mode, OLD.filing_locked)
  THEN
    RAISE EXCEPTION 'subsidy_items: ledger mode and filing lock are managed by RPCs'
      USING ERRCODE = '42501';
  END IF;

  -- S4: the lifecycle of a linked item moves through RPCs.
  IF v_is_api
    AND OLD.ledger_mode = 'linked'
    AND ROW(NEW.status, NEW.approved_amount, NEW.actual_amount, NEW.receipt_url)
      IS DISTINCT FROM ROW(OLD.status, OLD.approved_amount, OLD.actual_amount, OLD.receipt_url)
  THEN
    RAISE EXCEPTION 'subsidy_items: linked item must be changed through its RPC'
      USING ERRCODE = '42501';
  END IF;

  -- S5: a filing lock is never cleared.
  IF OLD.filing_locked AND NOT NEW.filing_locked THEN
    RAISE EXCEPTION 'subsidy_items: filing lock cannot be cleared'
      USING ERRCODE = '42501';
  END IF;

  -- S6: a linked item with links cannot fall back to virtual rows.
  IF OLD.ledger_mode = 'linked'
    AND NEW.ledger_mode = 'legacy_virtual'
    AND private.subsidy_item_has_links(OLD.id)
  THEN
    RAISE EXCEPTION 'subsidy_items: linked item with links cannot return to legacy mode'
      USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$$;

ALTER FUNCTION public.guard_subsidy_items_ledger_mode() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.guard_subsidy_items_ledger_mode() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER guard_subsidy_items_ledger_mode
  BEFORE INSERT OR UPDATE ON public.subsidy_items
  FOR EACH ROW EXECUTE FUNCTION public.guard_subsidy_items_ledger_mode();

-- ---------------------------------------------------------------------------
-- 4.6 delete_group_year_data: the live definition (pg_get_functiondef after
-- a reset, including the Tier 7 guard injected by 20261204180000) with a
-- refusal when the group year holds subsidy-linked transactions.
-- CREATE OR REPLACE keeps the owner, ACL and SECURITY DEFINER attribute.
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.delete_group_year_data(p_group_id uuid, p_fiscal_year integer)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_actor uuid;
  v_admin boolean;
  v_accounting boolean;
  v_is_current boolean;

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
  IF auth.uid() IS NULL OR auth.role() IS DISTINCT FROM 'authenticated' THEN
    RAISE EXCEPTION 'Authenticated user required' USING ERRCODE = '42501';
  END IF;
  v_actor := auth.uid();
  IF p_group_id IS NULL OR p_fiscal_year IS NULL OR p_fiscal_year NOT BETWEEN 2000 AND 2100 THEN
    RAISE EXCEPTION 'Invalid group year input' USING ERRCODE = '22023';
  END IF;
  v_admin := public.is_admin();
  v_accounting := public.has_role('会計');
  IF NOT (v_admin OR v_accounting) THEN
    RAISE EXCEPTION 'Group management permission required' USING ERRCODE = '42501';
  END IF;
  LOCK TABLE public.fiscal_years IN SHARE MODE;
  SELECT fy.is_current INTO v_is_current FROM public.fiscal_years AS fy WHERE fy.year = p_fiscal_year;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Fiscal year not found' USING ERRCODE = 'P0002';
  END IF;
  IF NOT v_admin AND v_is_current IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'Budget permission required' USING ERRCODE = '42501';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.subsidy_item_links AS l
    JOIN public.transactions AS t ON t.id = l.transaction_id
    WHERE t.accounting_group_id = p_group_id AND t.fiscal_year_id = p_fiscal_year
  ) THEN
    RAISE EXCEPTION 'Group year has subsidy-linked transactions' USING ERRCODE = '23503';
  END IF;
  DELETE FROM public.transactions AS t
  WHERE t.accounting_group_id = p_group_id AND t.fiscal_year_id = p_fiscal_year;
  DELETE FROM public.budgets AS b
  WHERE b.accounting_group_id = p_group_id AND b.fiscal_year_id = p_fiscal_year;
END;
$function$;

DO $verify$
BEGIN
  IF pg_catalog.strpos(
    pg_catalog.pg_get_functiondef('public.delete_group_year_data(uuid,integer)'::regprocedure),
    'public.is_tier7()'
  ) = 0 THEN
    RAISE EXCEPTION 'delete_group_year_data lost its Tier 7 guard';
  END IF;
END;
$verify$;

COMMIT;
